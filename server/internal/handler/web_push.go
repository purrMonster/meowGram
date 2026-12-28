package handler

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/repository"
	"meowgram/server/internal/webpush"
)

// WebPushPath is where a browser or Home Screen app turns notifications on (PUT)
// or off (DELETE) for the signed-in person.
const WebPushPath = "/api/push/web"

// WebPushStore keeps each person's devices.
type WebPushStore interface {
	Save(ctx context.Context, sub string, device repository.WebPushSubscription) error
	Delete(ctx context.Context, sub, endpoint string) error
}

// RegisterWebPushRoutes adds PUT and DELETE. human must authenticate a person;
// bots never get here, since no route but sending and reading admits them.
func RegisterWebPushRoutes(mux *http.ServeMux, store WebPushStore, logger *slog.Logger, human func(http.Handler) http.Handler) {
	handle := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, ok := auth.UserFromContext(r.Context())
		if !ok || user == nil {
			writeSyncJSONError(w, http.StatusUnauthorized, "unauthorized", "bearer authentication required")
			return
		}
		// The shape of PushSubscription.toJSON(). DELETE needs the endpoint only.
		var input struct {
			Endpoint       string   `json:"endpoint"`
			ExpirationTime *float64 `json:"expirationTime"`
			Keys           *struct {
				P256dh string `json:"p256dh"`
				Auth   string `json:"auth"`
			} `json:"keys"`
		}
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&input) != nil || decoder.Decode(&struct{}{}) != io.EOF {
			writeSyncJSONError(w, http.StatusBadRequest, "invalid_subscription", "send the browser's push subscription")
			return
		}
		// The same check runs again before each alert: the server only ever posts
		// to a known push service.
		if !webpush.ValidEndpoint(input.Endpoint) {
			writeSyncJSONError(w, http.StatusBadRequest, "unsupported_push_service", "this browser's push service is not supported")
			return
		}
		var err error
		if r.Method == http.MethodPut {
			if input.Keys == nil || !webpush.ValidKeys(input.Keys.P256dh, input.Keys.Auth) {
				writeSyncJSONError(w, http.StatusBadRequest, "invalid_subscription", "send the browser's push subscription")
				return
			}
			err = store.Save(r.Context(), user.AutheliaSub, repository.WebPushSubscription{
				Endpoint: input.Endpoint, P256dh: input.Keys.P256dh, Auth: input.Keys.Auth,
			})
		} else {
			err = store.Delete(r.Context(), user.AutheliaSub, input.Endpoint)
		}
		if err != nil {
			logger.Error("Web push registration failed", "method", r.Method)
			writeSyncJSONError(w, http.StatusInternalServerError, "internal_error", "try again in a moment")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
	mux.Handle("PUT "+WebPushPath, NoStore(human(handle)))
	mux.Handle("DELETE "+WebPushPath, NoStore(human(handle)))
}
