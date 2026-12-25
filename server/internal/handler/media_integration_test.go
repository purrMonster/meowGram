package handler

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"meowgram/server/internal/immich"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

var (
	testPhoto = append([]byte("\xff\xd8\xff\xe0 synthetic photo "), bytes.Repeat([]byte("p"), 5000)...)
	testVideo = append([]byte("\x00\x00\x00\x18ftypisom synthetic video "), bytes.Repeat([]byte("v"), 9000)...)
)

// fakeImmich answers like Immich 3.4 on the six calls the server makes.
type fakeImmich struct {
	mu       sync.Mutex
	files    map[string][]byte
	uploads  int
	status   int           // for uploads, if not zero
	hold     chan struct{} // uploads wait for this, if set
	notReady bool
	slow     time.Duration // pause in the middle of a download
	cut      bool          // stop in the middle of a download
	log      *lockedBuffer
}

type lockedBuffer struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (l *lockedBuffer) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.b.Write(p)
}
func (l *lockedBuffer) String() string { l.mu.Lock(); defer l.mu.Unlock(); return l.b.String() }

func (f *fakeImmich) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("x-api-key") != "synthetic-key" || r.Header.Get("X-Test-User") != "" || r.Header.Get("Authorization") != "" {
		w.WriteHeader(401)
		return
	}
	path := strings.Split(strings.TrimPrefix(r.URL.Path, "/api/assets"), "/")
	if r.Method == "POST" {
		f.mu.Lock()
		hold, status := f.hold, f.status
		f.mu.Unlock()
		if hold != nil {
			<-hold
		}
		if status != 0 {
			w.WriteHeader(status)
			return
		}
		file, _, err := r.FormFile("assetData")
		if err != nil {
			w.WriteHeader(400)
			return
		}
		data, _ := io.ReadAll(file)
		f.mu.Lock()
		defer f.mu.Unlock()
		f.uploads++
		id := uuid.NewSHA1(uuid.NameSpaceOID, data).String()
		_, known := f.files[id]
		f.files[id] = data
		if known {
			fmt.Fprintf(w, `{"id":%q,"status":"duplicate"}`, id)
			return
		}
		w.WriteHeader(201)
		fmt.Fprintf(w, `{"id":%q,"status":"created"}`, id)
		return
	}
	f.mu.Lock()
	data, ok := f.files[path[1]]
	notReady, slow, cut := f.notReady, f.slow, f.cut
	f.mu.Unlock()
	switch {
	case !ok:
		w.WriteHeader(400)
	case len(path) == 2:
		io.WriteString(w, `{}`)
	case path[2] == "thumbnail" && notReady:
		w.WriteHeader(404)
	case path[2] == "thumbnail":
		w.Header().Set("Content-Type", "image/webp")
		io.WriteString(w, "small "+r.URL.Query().Get("size"))
	case slow > 0 || cut:
		w.Header().Set("Content-Length", fmt.Sprint(len(data)))
		w.Header().Set("Content-Type", "video/mp4")
		w.Write(data[:100])
		w.(http.Flusher).Flush()
		if cut {
			panic(http.ErrAbortHandler)
		}
		time.Sleep(slow)
		w.Write(data[100:])
	default:
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	}
}

type mediaFixture struct {
	*socketFixture
	immich *fakeImmich
	media  *Media
}

func newMediaFixture(t *testing.T) *mediaFixture {
	t.Helper()
	f := &mediaFixture{socketFixture: newSocketFixture(t), immich: &fakeImmich{files: map[string][]byte{}, log: &lockedBuffer{}}}
	upstream := httptest.NewServer(f.immich)
	t.Cleanup(upstream.Close)
	key := filepath.Join(t.TempDir(), "key")
	if err := os.WriteFile(key, []byte("synthetic-key"), 0o600); err != nil {
		t.Fatal(err)
	}
	client, err := immich.New(immich.Config{APIURL: upstream.URL + "/api", KeyFile: key})
	if err != nil {
		t.Fatal(err)
	}
	messages := repository.NewMessageRepository(f.db)
	f.media = &Media{Files: client, Uploads: repository.NewMediaRepository(f.db), Messages: messages, Service: f.hub.MessageService(messages),
		Logger: slog.New(slog.NewTextHandler(f.immich.log, nil)), ImageMaxBytes: 10_000, VideoMaxBytes: 20_000, Timeout: 20 * time.Second, stall: 2 * time.Second}
	f.media.Register(f.mux, f.as, f.as)
	return f
}

func uploadForm(file []byte, fields ...string) (string, []byte) {
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	for i := 0; i < len(fields); i += 2 {
		_ = form.WriteField(fields[i], fields[i+1])
	}
	part, _ := form.CreateFormFile("file", "<script>.html")
	_, _ = part.Write(file)
	_ = form.Close()
	return form.FormDataContentType(), body.Bytes()
}

func (f *mediaFixture) share(user string, file []byte, fields ...string) (int, *model.Message) {
	f.t.Helper()
	contentType, body := uploadForm(file, fields...)
	status, data, _ := f.send(user, "POST", "/api/media", contentType, bytes.NewReader(body), "")
	if status != 201 {
		return status, nil
	}
	var m model.Message
	if err := json.Unmarshal(data, &m); err != nil || m.Media == nil {
		f.t.Fatalf("answer %s: %v", data, err)
	}
	return status, &m
}

// send gives status -1 if the connection broke before the answer was complete.
func (f *mediaFixture) send(user, method, path, contentType string, body io.Reader, byteRange string) (int, []byte, http.Header) {
	f.t.Helper()
	r, _ := http.NewRequest(method, f.url+path, body)
	r.Header.Set("X-Test-User", user)
	r.Header.Set("Content-Type", contentType)
	if byteRange != "" {
		r.Header.Set("Range", byteRange)
	}
	res, err := http.DefaultClient.Do(r)
	if err != nil {
		return -1, nil, nil
	}
	defer res.Body.Close()
	data, err := io.ReadAll(res.Body)
	if err != nil {
		return -1, data, res.Header
	}
	return res.StatusCode, data, res.Header
}

func (f *mediaFixture) get(user, id, variant, byteRange string) (int, []byte, http.Header) {
	f.t.Helper()
	return f.send(user, "GET", "/api/media/"+id+"/"+variant, "", nil, byteRange)
}

func TestSharedPhotoReachesOnlyTheGroup(t *testing.T) {
	f := newMediaFixture(t)
	ben, _ := f.dial(f.groupTicket("ben"), "")
	eve, _ := f.dial(f.ticket("eve", `{}`), "")
	status, sent := f.share("ann", testPhoto, "upload_key", uuid.NewString(), "channel_id", f.group, "caption", " Our cat ", "created_at", "2026-01-02T03:04:05Z")
	if status != 201 || sent.TextContent != "📷 Photo: Our cat" || sent.Media.Caption != "Our cat" || sent.Media.Kind != "image" || sent.Media.Mime != "image/jpeg" || sent.Media.Size != int64(len(testPhoto)) {
		t.Fatalf("%d %+v", status, sent)
	}
	frames := f.until(ben, "📷 Photo: Our cat")
	if live := frames[len(frames)-1]; live.Media == nil || *live.Media != *sent.Media || live.ID != sent.ID {
		t.Fatalf("live frame %+v", live)
	}
	// Reconnecting and catching up give the same.
	again, _ := f.dial(f.groupTicket("ben"), "")
	frames = f.until(again, "📷 Photo: Our cat")
	if frames[len(frames)-1].Media == nil {
		t.Fatal("history without media")
	}
	_, page := f.call("ben", "GET", "/api/messages/sync?after=1970-01-01T00:00:00Z&channel_id="+f.group, "")
	if !strings.Contains(string(page), `"media":{"id":"`+sent.Media.ID+`"`) {
		t.Fatalf("sync %s", page)
	}
	var asset string
	if err := f.db.QueryRow("SELECT provider_asset_id FROM media_assets").Scan(&asset); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(page), asset) {
		t.Fatal("Immich's ID was sent to the app")
	}

	for _, user := range []string{"ann", "ben"} {
		if status, data, header := f.get(user, sent.Media.ID, "original", ""); status != 200 || !bytes.Equal(data, testPhoto) || header.Get("Content-Type") != "image/jpeg" || header.Get("Cache-Control") != "private, no-store" {
			t.Fatalf("%s: %d %v", user, status, header)
		}
	}
	if status, data, header := f.get("ben", sent.Media.ID, "thumbnail", ""); status != 200 || string(data) != "small thumbnail" || header.Get("Content-Type") != "image/webp" {
		t.Fatalf("%d %s", status, data)
	}
	missingStatus, missing, _ := f.get("eve", uuid.NewString(), "thumbnail", "")
	for _, variant := range []string{"thumbnail", "preview", "original", "video", "faces"} {
		if status, data, _ := f.get("eve", sent.Media.ID, variant, ""); status != 404 || status != missingStatus || !bytes.Equal(data, missing) {
			t.Fatalf("outsider got %d %s", status, data)
		}
	}
	// The outsider's socket must have stayed silent.
	f.share("ann", testPhoto, "upload_key", uuid.NewString())
	for _, m := range f.until(eve, "📷 Photo") {
		if m.ChannelID != nil {
			t.Fatalf("outsider received %+v", m)
		}
	}

	// Leaving takes the photo away at once; the lounge one stays.
	if err := f.store.ChangeMember(context.Background(), "ann", f.group, repository.PrincipalRef{Kind: "human", ID: "ben"}, false); err != nil {
		t.Fatal(err)
	}
	if status, _, _ := f.get("ben", sent.Media.ID, "original", ""); status != 404 {
		t.Fatalf("removed member got %d", status)
	}
	if status, _ := f.share("ben", testPhoto, "upload_key", uuid.NewString(), "channel_id", f.group); status != 403 {
		t.Fatalf("removed member shared: %d", status)
	}
}

func TestSharingRefusals(t *testing.T) {
	f := newMediaFixture(t)
	key := uuid.NewString()
	for name, test := range map[string]struct {
		user   string
		file   []byte
		fields []string
		want   int
	}{
		"not a member":      {"eve", testPhoto, []string{"upload_key", key, "channel_id", f.group}, 403},
		"unknown group":     {"ann", testPhoto, []string{"upload_key", key, "channel_id", uuid.NewString()}, 403},
		"no key":            {"ann", testPhoto, nil, 400},
		"bad key":           {"ann", testPhoto, []string{"upload_key", "1"}, 400},
		"unknown field":     {"ann", testPhoto, []string{"upload_key", key, "album", "x"}, 400},
		"repeated field":    {"ann", testPhoto, []string{"upload_key", key, "upload_key", key}, 400},
		"caption too long":  {"ann", testPhoto, []string{"upload_key", key, "caption", strings.Repeat("ä", 4000)}, 400},
		"page":              {"ann", []byte("<!DOCTYPE html><script>alert(1)</script>"), []string{"upload_key", key}, 415},
		"drawing":           {"ann", []byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`), []string{"upload_key", key}, 415},
		"audio":             {"ann", []byte("\x00\x00\x00\x18ftypM4A 0000"), []string{"upload_key", key}, 415},
		"empty":             {"ann", nil, []string{"upload_key", key}, 415},
		"photo too large":   {"ann", append(bytes.Clone(testPhoto), make([]byte, 9000)...), []string{"upload_key", uuid.NewString()}, 413},
		"larger video fine": {"ben", append(bytes.Clone(testVideo), make([]byte, 9000)...), []string{"upload_key", uuid.NewString()}, 201},
	} {
		if status, _ := f.share(test.user, test.file, test.fields...); status != test.want {
			t.Errorf("%s: got %d, want %d", name, status, test.want)
		}
	}
	var messages, assets int
	if err := f.db.QueryRow("SELECT (SELECT count(*) FROM messages),(SELECT count(*) FROM media_assets WHERE state='stored')").Scan(&messages, &assets); err != nil || messages != 1 || assets != 1 {
		t.Fatalf("messages=%d assets=%d %v", messages, assets, err)
	}
}

func TestRetriedUploadPostsOnce(t *testing.T) {
	f := newMediaFixture(t)
	key := uuid.NewString()
	fields := []string{"upload_key", key, "channel_id", f.group}

	// Immich is down: nothing is posted, and the same key works later.
	f.immich.status = 500
	if status, _ := f.share("ann", testVideo, fields...); status != 503 {
		t.Fatalf("status %d", status)
	}
	if strings.Contains(f.immich.log.String(), "synthetic-key") {
		t.Fatal("key in log")
	}
	f.immich.status = 0

	// The app disappears halfway.
	contentType, body := uploadForm(testVideo, fields...)
	reader, writer := io.Pipe()
	go func() { writer.Write(body[:2000]); writer.CloseWithError(io.ErrUnexpectedEOF) }()
	r, _ := http.NewRequest("POST", f.url+"/api/media", reader)
	r.Header.Set("X-Test-User", "ann")
	r.Header.Set("Content-Type", contentType)
	if _, err := http.DefaultClient.Do(r); err == nil {
		t.Fatal("the interrupted request succeeded")
	}
	var first *model.Message
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		status, m := f.share("ann", testVideo, fields...)
		if first = m; status == 201 {
			break
		}
		if status != 409 || time.Now().After(deadline) {
			t.Fatalf("status %d", status)
		}
	}
	if len(f.immich.files) != 1 {
		t.Fatalf("Immich kept %d files", len(f.immich.files))
	}
	// The interrupted request may still hold one of the person's two places.
	for deadline := time.Now().Add(5 * time.Second); f.media.active() > 0; time.Sleep(5 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("an upload never ended")
		}
	}
	// The answer was lost, so the app asks again, twice at the same time.
	uploads := f.immich.uploads
	var wait sync.WaitGroup
	for range 2 {
		wait.Go(func() {
			if status, again := f.share("ann", testVideo, fields...); status != 201 || again.ID != first.ID || again.Media.Kind != "video" {
				t.Errorf("retry: %d", status)
			}
		})
	}
	wait.Wait()
	if f.immich.uploads != uploads {
		t.Fatal("uploaded again")
	}
	// Someone else's key is their own.
	if status, other := f.share("ben", testVideo, fields...); status != 201 || other.ID == first.ID || other.Media.ID == first.Media.ID {
		t.Fatalf("other person: %d", status)
	}
	var count int
	if err := f.db.QueryRow("SELECT count(*) FROM messages").Scan(&count); err != nil || count != 2 {
		t.Fatalf("messages %d %v", count, err)
	}
	// Even to its owner the retry reveals nothing once they are out of the group.
	if err := f.store.ChangeMember(context.Background(), "ben", f.group, repository.PrincipalRef{Kind: "human", ID: "ann"}, false); err != nil {
		t.Fatal(err)
	}
	if status, _ := f.share("ann", testVideo, fields...); status != 403 {
		t.Fatalf("retry after removal: %d", status)
	}
}

// The app tries again after a 503 and gives up after a 400, so an outage of
// Immich must never look like a broken upload.
func TestImmichOutageIsAlwaysRetryable(t *testing.T) {
	f := newMediaFixture(t)
	f.immich.status = 500
	for i := range 150 {
		if status, _ := f.share("ann", testPhoto, "upload_key", uuid.NewString()); status != 503 {
			t.Fatalf("attempt %d: status %d", i, status)
		}
	}
}

func TestRemovalDuringUploadPostsNothing(t *testing.T) {
	f := newMediaFixture(t)
	f.immich.hold = make(chan struct{})
	result := make(chan int, 1)
	go func() {
		status, _ := f.share("ben", testPhoto, "upload_key", uuid.NewString(), "channel_id", f.group)
		result <- status
	}()
	for {
		var running int
		if err := f.db.QueryRow("SELECT count(*) FROM media_assets").Scan(&running); err != nil {
			t.Fatal(err)
		}
		if running == 1 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if err := f.store.ChangeMember(context.Background(), "ann", f.group, repository.PrincipalRef{Kind: "human", ID: "ben"}, false); err != nil {
		t.Fatal(err)
	}
	close(f.immich.hold)
	if status := <-result; status != 403 {
		t.Fatalf("status %d", status)
	}
	var count int
	if err := f.db.QueryRow("SELECT count(*) FROM messages").Scan(&count); err != nil || count != 0 {
		t.Fatalf("messages %d %v", count, err)
	}
}

func TestReadingMedia(t *testing.T) {
	f := newMediaFixture(t)
	_, sent := f.share("ann", testVideo, "upload_key", uuid.NewString())
	id := sent.Media.ID
	status, data, header := f.get("eve", id, "video", "bytes=10-19")
	if status != 206 || !bytes.Equal(data, testVideo[10:20]) || header.Get("Content-Range") != fmt.Sprintf("bytes 10-19/%d", len(testVideo)) || header.Get("Accept-Ranges") != "bytes" {
		t.Fatalf("range: %d %v", status, header)
	}
	if status, _, _ = f.get("eve", id, "video", "bytes=0-1,4-5"); status != 416 {
		t.Fatalf("two ranges: %d", status)
	}
	if status, _, _ = f.get("eve", id, "video", "bytes=999999-"); status != 416 {
		t.Fatalf("beyond the end: %d", status)
	}
	f.immich.notReady = true
	if status, data, header = f.get("eve", id, "preview", ""); status != 503 || !strings.Contains(string(data), "processing") || header.Get("Retry-After") == "" {
		t.Fatalf("not ready: %d %s", status, data)
	}
	// Longer than the server's one-second limit for ordinary requests.
	f.immich.slow = 1500 * time.Millisecond
	if status, data, _ = f.get("eve", id, "video", ""); status != 200 || !bytes.Equal(data, testVideo) {
		t.Fatalf("slow: %d, %d bytes", status, len(data))
	}
	f.immich.slow, f.immich.cut = 0, true
	if status, _, _ = f.get("eve", id, "video", ""); status != -1 {
		t.Fatalf("a cut-off file looked complete: %d", status)
	}
	f.immich.files = map[string][]byte{}
	if status, _, _ = f.get("eve", id, "preview", ""); status != 410 {
		t.Fatalf("deleted in Immich: %d", status)
	}
	_, photo := f.share("ann", testPhoto, "upload_key", uuid.NewString())
	if status, _, _ = f.get("ann", photo.Media.ID, "video", ""); status != 404 {
		t.Fatalf("photo as video: %d", status)
	}
}

func TestSlowUploadsAndTheirLimits(t *testing.T) {
	f := newMediaFixture(t)
	contentType, body := uploadForm(testVideo, "upload_key", uuid.NewString())
	reader, writer := io.Pipe()
	go func() {
		// Longer in total than the ordinary read limit of one second.
		for i := 0; i < len(body); i += len(body)/3 + 1 {
			_, _ = writer.Write(body[i:min(len(body), i+len(body)/3+1)])
			time.Sleep(600 * time.Millisecond)
		}
		writer.Close()
	}()
	if status, data, _ := f.send("ann", "POST", "/api/media", contentType, reader, ""); status != 201 {
		t.Fatalf("slow upload: %d %s", status, data)
	}

	// A stalled one ends by itself, and its place becomes free.
	f.immich.hold = make(chan struct{})
	results := make(chan int, 2)
	for range 2 {
		go func() {
			status, _ := f.share("ann", testPhoto, "upload_key", uuid.NewString())
			results <- status
		}()
	}
	for f.running() != 2 {
		time.Sleep(10 * time.Millisecond)
	}
	if status, _ := f.share("ann", testPhoto, "upload_key", uuid.NewString()); status != 429 {
		t.Fatalf("third at once: %d", status)
	}
	close(f.immich.hold)
	if a, b := <-results, <-results; a != 201 || b != 201 {
		t.Fatal(a, b)
	}
	if status, _ := f.share("ann", testPhoto, "upload_key", uuid.NewString()); status != 201 {
		t.Fatalf("afterwards: %d", status)
	}
	if f.running() != 0 || len(f.media.perUser) != 0 {
		t.Fatal("places not given back")
	}
}

func (f *mediaFixture) running() int {
	f.media.mu.Lock()
	defer f.media.mu.Unlock()
	return f.media.total
}

func TestBotsAreKeptAwayFromMedia(t *testing.T) {
	guard := ConversationBasicGuard(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }), "", "")
	for _, path := range []string{"/api/media", "/api/media/x/original"} {
		r := httptest.NewRequest("GET", path, nil)
		r.SetBasicAuth("bot", "password")
		w := httptest.NewRecorder()
		guard.ServeHTTP(w, r)
		if w.Code != 401 {
			t.Fatalf("%s: %d", path, w.Code)
		}
	}
}

func (h *Media) active() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.total
}
