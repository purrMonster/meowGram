package botauth

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/go-ldap/ldap/v3"
)

type allowAll struct{}

func (allowAll) Allow(string) (bool, time.Duration) { return true, 0 }

type rejecting struct{ err error }

func (r rejecting) Authenticate(context.Context, string, string) (Identity, error) {
	return Identity{}, r.err
}

func TestReaderRejectedCause(t *testing.T) {
	reader := &fakeConn{bind: func(string, string) error {
		return ldap.NewError(ldap.LDAPResultInvalidCredentials, errors.New("sensitive provider detail"))
	}}
	_, err := fakeDirectory(reader, &fakeConn{}).Authenticate(context.Background(), "bot", "test-value")
	if !errors.Is(err, ErrUnavailable) || Cause(err) != CauseReaderRejected {
		t.Fatalf("got %v cause %q", err, Cause(err))
	}
	other := &fakeConn{bind: func(string, string) error { return errors.New("sensitive provider detail") }}
	_, err = fakeDirectory(other, &fakeConn{}).Authenticate(context.Background(), "bot", "test-value")
	if err != ErrUnavailable || Cause(err) != "" {
		t.Fatalf("an outage got a cause: %v %q", err, Cause(err))
	}
}

// The client sees the same answer whatever the cause; only the log says more.
func TestGateLogsCause(t *testing.T) {
	for _, tt := range []struct {
		err    error
		status int
		want   string
	}{
		{because(ErrCredentials, CauseUserNotVisible), 401, `"cause":"user_not_visible"`},
		{because(ErrCredentials, CausePasswordRejected), 401, `"cause":"password_rejected"`},
		{because(ErrUnavailable, CauseReaderRejected), 503, `"cause":"reader_rejected"`},
		{ErrCredentials, 401, ""},
	} {
		var logs bytes.Buffer
		gate := Gate{SyncPath: "/sync", SendPath: "/send", Timeout: time.Second, Logger: slog.New(slog.NewJSONHandler(&logs, nil)),
			Ingress: allowAll{}, API: allowAll{}, Directory: rejecting{tt.err},
			Resolve: func(context.Context, Identity) (Principal, error) {
				t.Fatal("resolved a rejected bot")
				return Principal{}, nil
			},
			HumanOnly: func(h http.Handler) http.Handler { return h }}
		handler, err := gate.Handler(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
		if err != nil {
			t.Fatal(err)
		}
		r := httptest.NewRequest("GET", "http://example.com/sync", nil)
		r.TLS = &tls.ConnectionState{}
		r.SetBasicAuth("bot", "private-test-value")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != tt.status {
			t.Fatalf("status %d, expected %d", w.Code, tt.status)
		}
		if tt.want != "" && !strings.Contains(logs.String(), tt.want) {
			t.Fatalf("log %s lacks %s", logs.String(), tt.want)
		}
		if tt.want == "" && strings.Contains(logs.String(), `"cause"`) {
			t.Fatal("a plain rejection got a cause")
		}
		seen := w.Body.String() + strings.Join(w.Header().Values("WWW-Authenticate"), " ")
		for _, leak := range []string{"private-test-value", "cause", "user_not_visible", "password_rejected", "reader_rejected", "hint"} {
			if strings.Contains(seen, leak) {
				t.Fatal("the client saw the cause")
			}
		}
		if strings.Contains(logs.String(), "private-test-value") {
			t.Fatal("password logged")
		}
	}
}
