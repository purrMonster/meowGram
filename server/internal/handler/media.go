package handler

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"mime"
	"mime/multipart"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/immich"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

// MediaPath is where photos and videos are shared and read.
const MediaPath = "/api/media"

const (
	maxUploads        = 4
	maxUploadsPerUser = 2
	maxMediaField     = 20 << 10 // a 4000-character caption, in the longest encoding
	// A transfer may take long, but not stand still for longer than this.
	mediaStall = 30 * time.Second
)

var (
	errFileTooLarge = errors.New("file too large")
	errUploadBroken = errors.New("upload interrupted")
)

// MediaFiles is Immich, or a stand-in for it.
type MediaFiles interface {
	Upload(ctx context.Context, name string, created time.Time, file io.Reader) (string, error)
	Open(ctx context.Context, asset string, variant immich.Variant, byteRange string) (*http.Response, error)
}

// Media lets people share photos and videos. Immich keeps the files; who may see
// one is decided here, on every request, by who may read its message.
type Media struct {
	Files         MediaFiles
	Uploads       *repository.MediaRepository
	Messages      *repository.MessageRepository
	Service       *chat.MessageService
	Logger        *slog.Logger
	ImageMaxBytes int64
	VideoMaxBytes int64
	Timeout       time.Duration

	stall   time.Duration // mediaStall unless a test shortens it
	mu      sync.Mutex
	total   int
	perUser map[string]int
}

// Register adds the routes. Both guards must admit people only, never bots.
func (h *Media) Register(mux *http.ServeMux, upload, read func(http.Handler) http.Handler) {
	if h.stall == 0 {
		h.stall = mediaStall
	}
	mux.Handle("POST "+MediaPath, NoStore(upload(http.HandlerFunc(h.upload))))
	mux.Handle("GET "+MediaPath+"/{id}/{variant}", NoStore(read(http.HandlerFunc(h.read))))
}

func (h *Media) enter(sub string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.total >= maxUploads || h.perUser[sub] >= maxUploadsPerUser {
		return false
	}
	if h.perUser == nil {
		h.perUser = map[string]int{}
	}
	h.total++
	h.perUser[sub]++
	return true
}

func (h *Media) leave(sub string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.total--
	if h.perUser[sub]--; h.perUser[sub] == 0 {
		delete(h.perUser, sub)
	}
}

// uploadFields are the form fields that come before the file.
type uploadFields struct {
	key     string
	channel *string
	caption string
	created time.Time
}

// upload takes one multipart form: upload_key, then optionally channel_id, caption
// and created_at, then file. It answers with the posted message. The same
// upload_key always gives the same message, so the app can retry without care.
func (h *Media) upload(w http.ResponseWriter, r *http.Request) {
	user, ok := auth.UserFromContext(r.Context())
	if !ok || user == nil {
		writeSyncJSONError(w, 401, "unauthorized", "bearer authentication required")
		return
	}
	if !h.enter(user.AutheliaSub) {
		mediaRetry(w, 429, "busy", "too many uploads at once", 5)
		return
	}
	defer h.leave(user.AutheliaSub)
	ctx, cancel, body := h.patient(w, r)
	defer cancel()

	form, err := r.MultipartReader()
	if err != nil {
		writeSyncJSONError(w, 415, "unsupported_media_type", "multipart/form-data required")
		return
	}
	fields, file, err := readUploadFields(form)
	if err != nil {
		writeSyncJSONError(w, 400, "invalid_request", "invalid upload form")
		return
	}
	h.post(ctx, w, r, user, fields, file, body)
}

// patient gives a request the time that a large file needs. The server's own
// deadlines are meant for small requests.
func (h *Media) patient(w http.ResponseWriter, r *http.Request) (context.Context, context.CancelFunc, *steadyReader) {
	control := http.NewResponseController(w)
	_ = control.SetWriteDeadline(time.Now().Add(h.Timeout + h.stall))
	body := &steadyReader{reader: r.Body, stall: h.stall, control: control}
	r.Body = struct {
		io.Reader
		io.Closer
	}{body, r.Body}
	ctx, cancel := context.WithTimeout(r.Context(), h.Timeout)
	return ctx, cancel, body
}

// post stores one file and posts it as user, then answers with the message.
func (h *Media) post(ctx context.Context, w http.ResponseWriter, r *http.Request, user *model.User, fields uploadFields, file io.Reader, body *steadyReader) {
	if err := h.Service.Attempt(user.AutheliaSub); err != nil {
		var rate *chat.MessageRateError
		wait := 1
		if errors.As(err, &rate) {
			wait = max(1, int(math.Ceil(rate.RetryAfter.Seconds())))
		}
		mediaRetry(w, 429, "rate_limited", "too many messages", wait)
		return
	}
	if err := h.Messages.CanRead(ctx, repository.SendPrincipal{Kind: "human", ID: user.AutheliaSub}, fields.channel); err != nil {
		conversationError(w, err)
		return
	}
	start := bufio.NewReaderSize(file, 4096)
	head, err := start.Peek(12)
	if err != nil && !errors.Is(err, io.EOF) {
		writeSyncJSONError(w, 400, "invalid_request", "invalid upload form")
		return
	}
	kind, known := sniffMedia(head)
	if !known {
		writeSyncJSONError(w, 415, "unsupported_media_type", "not a supported photo or video")
		return
	}
	limit := h.ImageMaxBytes
	if kind.kind == "video" {
		limit = h.VideoMaxBytes
	}
	counted := &limitedFile{reader: start, limit: limit}

	upload, err := h.Uploads.Begin(ctx, user.AutheliaSub, fields.key, kind.kind, kind.mime, fields.caption, h.Timeout+time.Minute)
	if errors.Is(err, repository.ErrUploadRunning) {
		mediaRetry(w, 409, "upload_running", "this upload is already running", 5)
		return
	}
	if err != nil {
		h.Logger.Error("Could not record an upload", "error", err)
		conversationError(w, err)
		return
	}
	if upload.Stored {
		// The app may still be sending. Hear it out, or it sees a broken connection
		// instead of the answer.
		_, _ = io.Copy(io.Discard, counted)
	} else if err = h.store(ctx, upload.ID, kind, fields.created, counted); err != nil {
		// Immich may have given up halfway: stop waiting for the rest of the file.
		// That can end the request's context too, so look at it first.
		gone := r.Context().Err() != nil
		body.stop()
		// Go cancels everything on a connection whose read deadline has passed, so
		// the next request on this one would fail.
		w.Header().Set("Connection", "close")
		h.uploadError(w, err, gone)
		return
	}

	message, err := h.Service.SendMedia(context.WithoutCancel(ctx), user.AutheliaSub, user.Username, upload.ID, fields.channel)
	if err != nil && !chat.IsDurableSend(err) {
		if !errors.Is(err, repository.ErrConversationForbidden) {
			h.Logger.Error("Could not post an uploaded file", "error", err)
		}
		conversationError(w, err)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(http.StatusCreated)
	_ = json.NewEncoder(w).Encode(message)
}

// store sends the file to Immich and records the outcome, even if the app has
// gone away in the meantime: its next attempt depends on it.
func (h *Media) store(ctx context.Context, id string, kind mediaType, created time.Time, file *limitedFile) error {
	asset, err := h.Files.Upload(ctx, "meowgram-"+id+"."+kind.ext, created, file)
	record, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
	defer cancel()
	if err != nil {
		if failed := h.Uploads.Finish(record, id, "", 0); failed != nil {
			h.Logger.Error("Could not record a failed upload", "error", failed)
		}
		return err
	}
	return h.Uploads.Finish(record, id, asset, file.count)
}

func (h *Media) uploadError(w http.ResponseWriter, err error, gone bool) {
	switch {
	case errors.Is(err, errFileTooLarge):
		writeSyncJSONError(w, 413, "too_large", "file too large")
	case errors.Is(err, immich.ErrRejected):
		writeSyncJSONError(w, 415, "unsupported_media_type", "not a supported photo or video")
	case errors.Is(err, errUploadBroken), gone:
		writeSyncJSONError(w, 400, "interrupted", "upload interrupted")
	case errors.Is(err, context.DeadlineExceeded):
		mediaRetry(w, 504, "timeout", "the upload took too long", 5)
	default:
		h.Logger.Error("Photo or video upload failed", "error", err)
		mediaRetry(w, 503, "media_unavailable", "photo storage is unavailable", 5)
	}
}

func readUploadFields(form *multipart.Reader) (uploadFields, *multipart.Part, error) {
	fields := uploadFields{created: time.Now().UTC()}
	seen := map[string]bool{}
	for {
		part, err := form.NextPart()
		if err != nil {
			return fields, nil, err
		}
		name := part.FormName()
		if seen[name] {
			return fields, nil, repository.ErrConversationInput
		}
		seen[name] = true
		if name == "file" {
			if fields.key == "" {
				return fields, nil, repository.ErrConversationInput
			}
			return fields, part, nil
		}
		raw, err := io.ReadAll(io.LimitReader(part, maxMediaField+1))
		if err != nil || len(raw) > maxMediaField {
			return fields, nil, repository.ErrConversationInput
		}
		value := string(raw)
		switch name {
		case "upload_key":
			key, err := uuid.Parse(value)
			if err != nil {
				return fields, nil, err
			}
			fields.key = key.String()
		case "channel_id":
			channel, err := repository.ParseChannel(value)
			if err != nil {
				return fields, nil, err
			}
			fields.channel = &channel
		case "caption":
			fields.caption = strings.TrimSpace(value)
			if !chat.ValidCaption(fields.caption) {
				return fields, nil, repository.ErrConversationInput
			}
		case "created_at":
			created, err := time.Parse(time.RFC3339Nano, value)
			if err != nil {
				return fields, nil, err
			}
			// A phone with a wrong clock must not file its photos in the future.
			if created.Before(fields.created) && created.Year() >= 1970 {
				fields.created = created.UTC()
			}
		default:
			return fields, nil, repository.ErrConversationInput
		}
	}
}

// read streams one form of a photo or video.
func (h *Media) read(w http.ResponseWriter, r *http.Request) {
	user, ok := auth.UserFromContext(r.Context())
	if !ok || user == nil {
		writeSyncJSONError(w, 401, "unauthorized", "bearer authentication required")
		return
	}
	media, err := h.Uploads.Readable(r.Context(), user.AutheliaSub, r.PathValue("id"))
	variant := immich.Variant(r.PathValue("variant"))
	switch variant {
	case immich.Thumbnail, immich.Preview, immich.Original:
	case immich.Video:
		if err == nil && media.Kind != "video" {
			err = repository.ErrMediaNotFound
		}
	default:
		err = repository.ErrMediaNotFound
	}
	if errors.Is(err, repository.ErrMediaNotFound) {
		writeSyncJSONError(w, 404, "not_found", "no such photo or video")
		return
	}
	if err != nil {
		h.Logger.Error("Could not look up a photo or video", "error", err)
		conversationError(w, err)
		return
	}
	control := http.NewResponseController(w)
	_ = control.SetReadDeadline(time.Time{}) // or a slow download would be cut off
	_ = control.SetWriteDeadline(time.Now().Add(2 * time.Minute))
	file, err := h.Files.Open(r.Context(), media.Asset, variant, r.Header.Get("Range"))
	if err != nil {
		switch {
		case r.Context().Err() != nil:
		case errors.Is(err, immich.ErrNotReady):
			mediaRetry(w, 503, "processing", "still being prepared", 3)
		case errors.Is(err, immich.ErrGone):
			writeSyncJSONError(w, 410, "gone", "deleted from the photo library")
		case errors.Is(err, immich.ErrRange):
			writeSyncJSONError(w, 416, "invalid_range", "range not satisfiable")
		default:
			h.Logger.Error("Could not read a photo or video", "error", err)
			mediaRetry(w, 503, "media_unavailable", "photo storage is unavailable", 5)
		}
		return
	}
	defer file.Body.Close()

	header := w.Header()
	contentType := media.Mime
	if variant != immich.Original {
		contentType = safeMediaType(file.Header.Get("Content-Type"), variant)
	}
	if contentType == "" {
		h.Logger.Error("Immich answered with an unexpected type")
		mediaRetry(w, 503, "media_unavailable", "photo storage is unavailable", 5)
		return
	}
	header.Set("Content-Type", contentType)
	header.Set("Cache-Control", "private, no-store")
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Content-Security-Policy", "default-src 'none'; sandbox")
	if variant == immich.Original || variant == immich.Video {
		header.Set("Accept-Ranges", "bytes")
	}
	if file.ContentLength >= 0 {
		header.Set("Content-Length", strconv.FormatInt(file.ContentLength, 10))
	}
	if file.StatusCode == http.StatusPartialContent {
		header.Set("Content-Range", file.Header.Get("Content-Range"))
	}
	w.WriteHeader(file.StatusCode)
	buffer := make([]byte, 64<<10)
	for {
		n, err := file.Body.Read(buffer)
		if n > 0 {
			_ = control.SetWriteDeadline(time.Now().Add(h.stall))
			if _, writeErr := w.Write(buffer[:n]); writeErr != nil {
				return
			}
		}
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			// The only way left to tell the app that this isn't the whole file.
			panic(http.ErrAbortHandler)
		}
	}
}

// safeMediaType passes on only plain picture and video types.
func safeMediaType(raw string, variant immich.Variant) string {
	parsed, _, err := mime.ParseMediaType(raw)
	if err != nil {
		return ""
	}
	if variant == immich.Video {
		if strings.HasPrefix(parsed, "video/") {
			return parsed
		}
		return ""
	}
	switch parsed {
	case "image/jpeg", "image/webp", "image/png":
		return parsed
	}
	return ""
}

func mediaRetry(w http.ResponseWriter, status int, code, message string, seconds int) {
	w.Header().Set("Retry-After", strconv.Itoa(seconds))
	writeSyncJSONError(w, status, code, message)
}

// steadyReader allows a long upload as long as bytes keep coming.
type steadyReader struct {
	reader  io.Reader
	stall   time.Duration
	control *http.ResponseController
	mu      sync.Mutex
	stopped bool
}

func (s *steadyReader) Read(p []byte) (int, error) {
	s.mu.Lock()
	if s.stopped {
		s.mu.Unlock()
		return 0, errUploadBroken
	}
	_ = s.control.SetReadDeadline(time.Now().Add(s.stall))
	s.mu.Unlock()
	return s.reader.Read(p)
}

// stop ends a Read that is waiting for the client, and every later one.
func (s *steadyReader) stop() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopped = true
	_ = s.control.SetReadDeadline(time.Now())
}

// limitedFile counts the file and stops it at the limit.
type limitedFile struct {
	reader io.Reader
	limit  int64
	count  int64
}

func (f *limitedFile) Read(p []byte) (int, error) {
	n, err := f.reader.Read(p)
	f.count += int64(n)
	if f.count > f.limit {
		return 0, errFileTooLarge
	}
	if err != nil && !errors.Is(err, io.EOF) {
		err = errUploadBroken
	}
	return n, err
}
