package ntfy

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"testing"

	"meowgram/server/internal/chat"
)

// TestRealNtfy publishes to the pinned ntfy program that deploy/ntfy/probe.go
// started, through TLS as in production, and reads the alert as the app would.
func TestRealNtfy(t *testing.T) {
	raw := os.Getenv("MEOWGRAM_REAL_NTFY_URL")
	if raw == "" {
		t.Skip("use the verify-ntfy script: it supplies the real ntfy program")
	}
	read := func(topic string) (messages []map[string]any) {
		t.Helper()
		request, _ := http.NewRequest("GET", raw+"/"+topic+"/json?poll=1", nil)
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			t.Fatalf("read status %d", response.StatusCode)
		}
		for decoder := json.NewDecoder(response.Body); ; {
			var message map[string]any
			if err = decoder.Decode(&message); err == io.EOF {
				return messages
			} else if err != nil {
				t.Fatal(err)
			}
			messages = append(messages, message)
		}
	}
	f := setup(t, only("cat"), ok)
	target, err := url.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	front := httptest.NewTLSServer(httputil.NewSingleHostReverseProxy(target))
	defer front.Close()
	f.origin, f.client.Transport = front.URL, front.Client().Transport
	f.cfg.TokenFile = "" // like ntfy.sh, anyone may publish to a topic they know

	group := "10000000-0000-0000-0000-000000000001"
	activity := chat.PushActivity{ChannelID: &group, ExcludeHuman: "sender"}
	if err = f.PublishActivity(context.Background(), activity); err != nil {
		t.Fatal(err)
	}
	got := read(f.Topic("cat"))
	if len(got) != 1 {
		t.Fatalf("cat has %d alerts, want 1", len(got))
	}
	if got[0]["title"] != "meowGram" || got[0]["message"] != "New message" || strings.Contains(mustJSON(got), group) {
		t.Fatal("alert is not the generic one")
	}
	if len(read(f.Topic("muted"))) != 0 {
		t.Fatal("a muted person was alerted")
	}
	if err = f.SendTest(context.Background(), "muted"); err != nil || len(read(f.Topic("muted"))) != 1 || len(read(f.Topic("cat"))) != 1 {
		t.Fatalf("the test alert must reach only the person who asked: %v", err)
	}
}

func mustJSON(v any) string {
	data, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return string(data)
}
