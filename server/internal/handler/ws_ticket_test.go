package handler

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/model"
)

func TestTicketEndpointRequiresIdentityAndDisablesCaching(t *testing.T) {
	store := auth.NewWSTicketStore()
	handler := WSTicketHandler(store, slog.New(slog.NewTextHandler(io.Discard, nil)))
	req := httptest.NewRequest("POST", "/api/ws-ticket", nil)
	unauth := httptest.NewRecorder()
	handler.ServeHTTP(unauth, req)
	if unauth.Code != 401 {
		t.Fatalf("unauthenticated status %d", unauth.Code)
	}
	req = req.WithContext(context.WithValue(req.Context(), auth.UserContextKey, &model.User{ID: "user"}))
	res := httptest.NewRecorder()
	handler.ServeHTTP(res, req)
	if res.Code != 200 || res.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("ticket response is not successful and non-cacheable")
	}
	var body struct {
		Ticket    string `json:"ticket"`
		ExpiresIn int    `json:"expires_in"`
	}
	if err := json.Unmarshal(res.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body.ExpiresIn != 30 {
		t.Fatal("unexpected expiry")
	}
	user, _, ok := store.Consume(body.Ticket)
	if !ok || user.ID != "user" {
		t.Fatal("ticket does not authenticate its user")
	}
	if _, _, ok = store.Consume(body.Ticket); ok {
		t.Fatal("ticket replay accepted")
	}
}

func TestTicketNoStoreIncludesAuthenticationRejection(t *testing.T) {
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	for _, path := range []string{"/api/ws-ticket", "/custom/ticket"} {
		t.Run(path, func(t *testing.T) {
			called := false
			next := http.HandlerFunc(func(http.ResponseWriter, *http.Request) { called = true })
			guarded := NoStore(auth.Middleware(nil, nil, logger)(next))
			mux := http.NewServeMux()
			mux.Handle("POST "+path, guarded)
			request := httptest.NewRequest("POST", path, nil)
			request.SetBasicAuth("fixture", "fixture")
			response := httptest.NewRecorder()
			mux.ServeHTTP(response, request)
			if response.Code != 401 || response.Header().Get("Cache-Control") != "no-store" || called {
				t.Fatalf("status=%d cache=%q handler=%v", response.Code, response.Header().Get("Cache-Control"), called)
			}
		})
	}
}
