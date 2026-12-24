package ntfy

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"meowgram/server/internal/chat"
)

type alertFunc func(sub string) (bool, error)

func (f alertFunc) MayAlert(_ context.Context, _ *string, _, sub string) (bool, error) { return f(sub) }

func everyone(string) (bool, error) { return true, nil }

type received struct{ path, auth, title, body string }

type fixture struct {
	*Service
	mu    sync.Mutex
	calls []received
	files Config
}

func setup(t *testing.T, recipients string, eligible alertFunc, reply http.HandlerFunc) *fixture {
	t.Helper()
	f := &fixture{}
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		f.mu.Lock()
		f.calls = append(f.calls, received{r.URL.String(), r.Header.Get("Authorization"), r.Header.Get("Title"), string(body)})
		f.mu.Unlock()
		reply(w, r)
	}))
	t.Cleanup(server.Close)
	dir := t.TempDir()
	f.files = Config{BaseURL: server.URL, TokenFile: filepath.Join(dir, "token"), RecipientsFile: filepath.Join(dir, "recipients.json"), Timeout: 2 * time.Second}
	write(t, f.files.TokenFile, "tk_scratch\n")
	write(t, f.files.RecipientsFile, recipients)
	service, err := NewService(f.files, eligible)
	if err != nil {
		t.Fatal(err)
	}
	service.client.Transport = server.Client().Transport // trusts the scratch CA
	service.retryDelay = time.Millisecond
	f.Service = service
	return f
}

func write(t *testing.T, path, data string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func ok(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) }

func TestAlertsOnlyEligibleMappedPeopleWithGenericContent(t *testing.T) {
	f := setup(t, `{"cat":"topic-cat","muted":"topic-muted"}`, func(sub string) (bool, error) { return sub == "cat", nil }, ok)
	group := "10000000-0000-0000-0000-000000000001"
	if err := f.PublishActivity(context.Background(), chat.PushActivity{ChannelID: &group, ExcludeHuman: "sender"}); err != nil {
		t.Fatal(err)
	}
	want := received{"/topic-cat", "Bearer tk_scratch", "meowGram", "New message"}
	if len(f.calls) != 1 || f.calls[0] != want {
		t.Fatalf("calls=%+v", f.calls)
	}
}

func TestRetriesAreBoundedAndRecheckEligibility(t *testing.T) {
	for _, tc := range []struct {
		status, calls int
	}{{503, maxAttempts}, {429, maxAttempts}, {403, 1}, {302, 1}} {
		f := setup(t, `{"cat":"topic"}`, everyone, func(w http.ResponseWriter, _ *http.Request) {
			w.Header().Set("Location", "https://elsewhere.example.com/topic")
			w.WriteHeader(tc.status)
		})
		if err := f.PublishActivity(context.Background(), chat.PushActivity{}); err == nil || len(f.calls) != tc.calls {
			t.Fatalf("status %d: calls=%d err=%v", tc.status, len(f.calls), err)
		}
	}
	allowed := true
	f := setup(t, `{"cat":"topic"}`, func(string) (bool, error) { return allowed, nil }, func(w http.ResponseWriter, _ *http.Request) {
		allowed = false // muted or removed while the server was busy
		w.WriteHeader(503)
	})
	if err := f.PublishActivity(context.Background(), chat.PushActivity{}); err != nil || len(f.calls) != 1 {
		t.Fatalf("retried after removal: calls=%d err=%v", len(f.calls), err)
	}
}

func TestOneFailedPersonDoesNotStopOthersAndErrorsAreSafe(t *testing.T) {
	f := setup(t, `{"a":"secret-topic-a","b":"secret-topic-b"}`, everyone, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "a") {
			w.WriteHeader(403)
		}
	})
	err := f.PublishActivity(context.Background(), chat.PushActivity{})
	if len(f.calls) != 2 || !errors.Is(err, errDelivery) {
		t.Fatalf("calls=%d err=%v", len(f.calls), err)
	}
	f.origin = "https://127.0.0.1:1" // nothing listens: a raw error would name the topic
	err = f.PublishActivity(context.Background(), chat.PushActivity{})
	if err == nil || strings.Contains(err.Error(), "secret") || strings.Contains(err.Error(), "tk_") || strings.Contains(err.Error(), "127.0.0.1") {
		t.Fatalf("unsafe error: %v", err)
	}
}

func TestRemovingMappingStopsAlertsWithoutRestart(t *testing.T) {
	f := setup(t, `{"cat":"topic"}`, everyone, ok)
	write(t, f.files.RecipientsFile, `{}`)
	if err := f.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
		t.Fatal(err)
	}
	write(t, f.files.RecipientsFile, `{broken`)
	if err := f.PublishActivity(context.Background(), chat.PushActivity{}); !errors.Is(err, errRecipients) {
		t.Fatalf("broken mapping: %v", err)
	}
	if len(f.calls) != 0 {
		t.Fatal("alerted a removed mapping")
	}
}

func TestInvalidConfigurationStopsStartup(t *testing.T) {
	f := setup(t, `{}`, everyone, ok)
	for name, change := range map[string]func(*Config){
		"plain http":      func(c *Config) { c.BaseURL = "http://ntfy.example.com" },
		"credentials":     func(c *Config) { c.BaseURL = "https://user:pass@ntfy.example.com" },
		"path":            func(c *Config) { c.BaseURL = "https://ntfy.example.com/base" },
		"query":           func(c *Config) { c.BaseURL = "https://ntfy.example.com?x=1" },
		"empty fragment":  func(c *Config) { c.BaseURL = "https://ntfy.example.com#" },
		"no host":         func(c *Config) { c.BaseURL = "https://" },
		"missing token":   func(c *Config) { c.TokenFile += ".absent" },
		"missing mapping": func(c *Config) { c.RecipientsFile += ".absent" },
		"no timeout":      func(c *Config) { c.Timeout = 0 },
	} {
		cfg := f.files
		change(&cfg)
		if _, err := NewService(cfg, alertFunc(everyone)); err == nil {
			t.Errorf("%s accepted", name)
		}
	}
	for _, mapping := range []string{``, `null`, `[]`, `{"cat":7}`, `{"cat":"a/b"}`, `{"cat":"a%2Fb"}`, `{"cat":""}`, `{"":"topic"}`, `{"a":"same","b":"same"}`, `{"cat":"` + strings.Repeat("a", 65) + `"}`} {
		write(t, f.files.RecipientsFile, mapping)
		if _, err := NewService(f.files, alertFunc(everyone)); !errors.Is(err, errRecipients) {
			t.Errorf("mapping %q: %v", mapping, err)
		}
	}
}
