package handler

import (
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

type fakeWebPush struct {
	saved   map[string]repository.WebPushSubscription
	deleted []string
	err     error
}

func (f *fakeWebPush) Save(_ context.Context, sub string, d repository.WebPushSubscription) error {
	if f.err != nil {
		return f.err
	}
	f.saved[sub] = d
	return nil
}
func (f *fakeWebPush) Delete(_ context.Context, sub, endpoint string) error {
	f.deleted = append(f.deleted, sub+" "+endpoint)
	return f.err
}

func TestWebPushRegistrationIsTheCallersAndKnownServicesOnly(t *testing.T) {
	store := &fakeWebPush{saved: map[string]repository.WebPushSubscription{}}
	mux := http.NewServeMux()
	RegisterWebPushRoutes(mux, store, slog.New(slog.DiscardHandler), func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if sub := r.Header.Get("X-Test-User"); sub != "" {
				r = r.WithContext(context.WithValue(r.Context(), auth.UserContextKey, &model.User{AutheliaSub: sub}))
			}
			next.ServeHTTP(w, r)
		})
	})
	key, _ := ecdh.P256().GenerateKey(rand.Reader)
	p256dh := base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())
	secret := base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	call := func(method, user, body string) int {
		r := httptest.NewRequest(method, WebPushPath, strings.NewReader(body))
		r.Header.Set("X-Test-User", user)
		w := httptest.NewRecorder()
		mux.ServeHTTP(w, r)
		return w.Code
	}
	apple := "https://web.push.apple.com/QGuQyavXutnMH4"
	good := `{"endpoint":"` + apple + `","expirationTime":null,"keys":{"p256dh":"` + p256dh + `","auth":"` + secret + `"}}`

	if code := call("PUT", "", good); code != 401 {
		t.Fatalf("anonymous: %d", code)
	}
	if code := call("PUT", "cat", good); code != 204 || store.saved["cat"].Endpoint != apple || store.saved["cat"].P256dh != p256dh {
		t.Fatalf("register: %d %+v", code, store.saved)
	}
	for name, body := range map[string]string{
		"lan address":   strings.Replace(good, apple, "https://192.168.1.11/x", 1),
		"plain http":    strings.Replace(good, "https://", "http://", 1),
		"no keys":       `{"endpoint":"` + apple + `"}`,
		"bad key":       strings.Replace(good, p256dh, secret, 1),
		"unknown field": strings.Replace(good, `"expirationTime"`, `"owner"`, 1),
		"two objects":   good + good,
		"not json":      "endpoint=" + apple,
	} {
		if code := call("PUT", "dog", body); code != 400 {
			t.Errorf("%s: %d", name, code)
		}
	}
	if _, ok := store.saved["dog"]; ok {
		t.Fatal("a refused registration was saved")
	}
	if code := call("DELETE", "cat", `{"endpoint":"`+apple+`"}`); code != 204 || store.deleted[0] != "cat "+apple {
		t.Fatalf("delete: %d %v", code, store.deleted)
	}
	store.err = errors.New("database down: " + apple)
	if code := call("PUT", "cat", good); code != 500 {
		t.Fatalf("store failure: %d", code)
	}
	if code := call("GET", "cat", ""); code != 405 {
		t.Fatalf("GET: %d", code)
	}
}
