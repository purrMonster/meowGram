package handler

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/model"
)

type fakeAlerts struct {
	tested []string
	err    error
}

func (*fakeAlerts) Server() string          { return "https://ntfy.example.com" }
func (*fakeAlerts) Topic(sub string) string { return "topic-of-" + sub }
func (f *fakeAlerts) SendTest(_ context.Context, sub string) error {
	f.tested = append(f.tested, sub)
	return f.err
}

func TestAlertRoutesServeOnlyTheCaller(t *testing.T) {
	alerts := &fakeAlerts{}
	mux := http.NewServeMux()
	RegisterAlertRoutes(mux, alerts, slog.New(slog.DiscardHandler), func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if sub := r.Header.Get("X-Test-User"); sub != "" {
				r = r.WithContext(context.WithValue(r.Context(), auth.UserContextKey, &model.User{AutheliaSub: sub}))
			}
			next.ServeHTTP(w, r)
		})
	})
	guarded := ConversationBasicGuard(mux, "", "")
	call := func(method, path, user, authorization string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, path, nil)
		r.Header.Set("X-Test-User", user)
		if authorization != "" {
			r.Header.Set("Authorization", authorization)
		}
		w := httptest.NewRecorder()
		guarded.ServeHTTP(w, r)
		return w
	}
	w := call("GET", AlertsPath, "cat", "")
	if w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"server":"https://ntfy.example.com","topic":"topic-of-cat"}` || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	if w = call("GET", AlertsPath, "", ""); w.Code != 401 {
		t.Fatalf("anonymous: %d", w.Code)
	}
	if w = call("GET", AlertsPath, "cat", "Basic Ym90OnB3"); w.Code != 401 {
		t.Fatalf("bot: %d", w.Code)
	}
	if w = call("POST", AlertsPath+"/test", "cat", ""); w.Code != 204 {
		t.Fatalf("test: %d", w.Code)
	}
	alerts.err = errors.New("down")
	if w = call("POST", AlertsPath+"/test", "cat", ""); w.Code != 502 {
		t.Fatalf("provider down: %d", w.Code)
	}
	call("POST", AlertsPath+"/test", "cat", "")
	if w = call("POST", AlertsPath+"/test", "cat", ""); w.Code != 429 || len(alerts.tested) != 3 {
		t.Fatalf("fourth test at once: %d after %d", w.Code, len(alerts.tested))
	}
	if w = call("POST", AlertsPath+"/test", "felix", ""); w.Code != 502 || alerts.tested[3] != "felix" {
		t.Fatal("one person's tests must not use up another's")
	}
}
