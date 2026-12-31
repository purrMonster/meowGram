package handler

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

const (
	// ShareKeyPath is where a signed-in person makes, checks and ends their key.
	ShareKeyPath = "/api/share-key"
	// SharePath is the only place where that key opens anything.
	SharePath = "/api/share"
	// shareChatHeader names the chat, percent-encoded. A header, because request
	// logs hold addresses.
	shareChatHeader = "X-Meowgram-Chat"
)

// ShareKeys keeps each person's key for the iPhone Shortcut.
type ShareKeys interface {
	Create(ctx context.Context, sub string) (string, error)
	Get(ctx context.Context, sub string) (repository.ShareKey, error)
	Delete(ctx context.Context, sub string) error
	Person(ctx context.Context, key string) (*model.User, error)
}

// Share lets the iPhone Shortcut post photos and videos. iPhones don't let a web
// app into the share menu, and a Shortcut can't sign in through Authelia, so it
// holds a key that can list the person's chats and post files to them, no more.
type Share struct {
	Keys   ShareKeys
	Chats  ConversationStore
	Media  *Media
	Logger *slog.Logger
}

// Register adds the routes. human must admit signed-in people only; budget limits
// how often one person's key is used.
func (h *Share) Register(mux *http.ServeMux, human, budget func(http.Handler) http.Handler) {
	manage := NoStore(human(http.HandlerFunc(h.manage)))
	for _, method := range []string{"GET ", "POST ", "DELETE "} {
		mux.Handle(method+ShareKeyPath, manage)
	}
	mux.Handle("GET "+SharePath+"/chats", NoStore(h.withKey(budget(http.HandlerFunc(h.chats)))))
	mux.Handle("POST "+SharePath, NoStore(h.withKey(budget(http.HandlerFunc(h.upload)))))
}

// manage answers with the key only once, when it is made.
func (h *Share) manage(w http.ResponseWriter, r *http.Request) {
	user, ok := auth.UserFromContext(r.Context())
	if !ok || user == nil {
		writeSyncJSONError(w, 401, "unauthorized", "bearer authentication required")
		return
	}
	var err error
	switch r.Method {
	case http.MethodPost:
		var key string
		if key, err = h.Keys.Create(r.Context(), user.AutheliaSub); err == nil {
			shareJSON(w, 201, map[string]string{"key": key})
			return
		}
	case http.MethodDelete:
		if err = h.Keys.Delete(r.Context(), user.AutheliaSub); err == nil {
			w.WriteHeader(http.StatusNoContent)
			return
		}
	default:
		var key repository.ShareKey
		key, err = h.Keys.Get(r.Context(), user.AutheliaSub)
		if errors.Is(err, repository.ErrShareKey) {
			writeSyncJSONError(w, 404, "no_key", "no setup code yet")
			return
		}
		if err == nil {
			shareJSON(w, 200, key)
			return
		}
	}
	h.Logger.Error("Share key request failed", "method", r.Method, "error", err)
	conversationError(w, err)
}

// withKey admits only a share key. The Shortcut shows "message" as it is.
func (h *Share) withKey(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		scheme, key, _ := strings.Cut(r.Header.Get("Authorization"), " ")
		if !strings.EqualFold(scheme, "Bearer") {
			key = ""
		}
		user, err := h.Keys.Person(r.Context(), strings.TrimSpace(key))
		if errors.Is(err, repository.ErrShareKey) {
			writeSyncJSONError(w, 401, "unauthorized", "This setup code no longer works. Make a new one in meowGram.")
			return
		}
		if err != nil {
			h.Logger.Error("Could not check a share key", "error", err)
			conversationError(w, err)
			return
		}
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), auth.UserContextKey, user)))
	})
}

// chats lists the person's chats by name, the most recently used first.
func (h *Share) chats(w http.ResponseWriter, r *http.Request) {
	user, _ := auth.UserFromContext(r.Context())
	names, _, err := h.names(r.Context(), user.AutheliaSub)
	if err != nil {
		h.Logger.Error("Could not list chats for sharing", "error", err)
		conversationError(w, err)
		return
	}
	shareJSON(w, 200, map[string][]string{"chats": names})
}

// upload takes the bare file as the body: a Shortcut can't put the fields of a
// form in order. Every request posts a new message.
func (h *Share) upload(w http.ResponseWriter, r *http.Request) {
	user, _ := auth.UserFromContext(r.Context())
	name, err := url.PathUnescape(r.Header.Get(shareChatHeader))
	if err != nil || name == "" {
		writeSyncJSONError(w, 400, "invalid_request", "No chat was chosen.")
		return
	}
	_, chats, err := h.names(r.Context(), user.AutheliaSub)
	if err != nil {
		h.Logger.Error("Could not list chats for sharing", "error", err)
		conversationError(w, err)
		return
	}
	channel, ok := chats[name]
	if !ok {
		writeSyncJSONError(w, 404, "no_such_chat", "That chat has changed. Share again and pick it from the list.")
		return
	}
	if !h.Media.enter(user.AutheliaSub) {
		mediaRetry(w, 429, "busy", "Too many uploads at once. Try again in a moment.", 5)
		return
	}
	defer h.Media.leave(user.AutheliaSub)
	ctx, cancel, body := h.Media.patient(w, r)
	defer cancel()
	fields := uploadFields{key: uuid.NewString(), channel: channel, created: time.Now().UTC()}
	h.Media.post(ctx, w, r, user, fields, r.Body, body)
}

// names gives each chat a name of its own. Chats that would look alike all get
// the start of their ID, so that a photo can't land in the wrong one.
func (h *Share) names(ctx context.Context, sub string) ([]string, map[string]*string, error) {
	var all []repository.Conversation
	for cursor := ""; ; {
		page, err := h.Chats.List(ctx, sub, 100, cursor)
		if err != nil {
			return nil, nil, err
		}
		all = append(all, page.Conversations...)
		if page.NextCursor == nil {
			break
		}
		cursor = *page.NextCursor
	}
	count := map[string]int{}
	for _, c := range all {
		count[chatName(c, sub)]++
	}
	order, chats := make([]string, 0, len(all)), make(map[string]*string, len(all))
	for _, c := range all {
		name := chatName(c, sub)
		if count[name] > 1 && c.ChannelID != nil {
			name += " (" + (*c.ChannelID)[:8] + ")"
		}
		order, chats[name] = append(order, name), c.ChannelID
	}
	return order, chats, nil
}

// chatName is what the app shows for a chat, on one line.
func chatName(c repository.Conversation, sub string) string {
	if c.ChannelID == nil {
		return "The lounge"
	}
	if c.Name != nil && strings.TrimSpace(*c.Name) != "" {
		return strings.Join(strings.Fields(*c.Name), " ")
	}
	const shown = 3
	var others []string
	for _, m := range c.MemberSummary.Members {
		if m.Kind != "human" || m.ID != sub {
			others = append(others, m.DisplayLabel)
		}
	}
	if len(others) == 0 {
		return "Just you"
	}
	more := c.MemberSummary.Count - 1 - min(shown, len(others))
	name := strings.Join(others[:min(shown, len(others))], ", ")
	if more > 0 {
		name += " +" + strconv.Itoa(more)
	}
	return name
}

func shareJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
