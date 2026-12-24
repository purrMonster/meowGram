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
// started, through TLS as in production, and reads the alert as its owner would.
func TestRealNtfy(t *testing.T) {
	raw := os.Getenv("MEOWGRAM_REAL_NTFY_URL")
	if raw == "" {
		t.Skip("use the verify-ntfy script: it supplies the real ntfy program")
	}
	topicA, topicB := os.Getenv("NTFY_TOPIC_A"), os.Getenv("NTFY_TOPIC_B")
	read := func(user, topic string) (messages []map[string]any) {
		t.Helper()
		request, _ := http.NewRequest("GET", raw+"/"+topic+"/json?poll=1", nil)
		request.SetBasicAuth(user, os.Getenv("NTFY_PASSWORD_"+strings.ToUpper(user[len(user)-1:])))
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
	before := len(read("reader-a", topicA))

	f := setup(t, `{"cat":"`+topicA+`","muted":"`+topicB+`"}`, func(sub string) (bool, error) { return sub == "cat", nil }, ok)
	target, err := url.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	front := httptest.NewTLSServer(httputil.NewSingleHostReverseProxy(target))
	defer front.Close()
	f.origin, f.client.Transport = front.URL, front.Client().Transport
	write(t, f.files.TokenFile, os.Getenv("NTFY_PUBLISHER_TOKEN"))

	group := "10000000-0000-0000-0000-000000000001"
	activity := chat.PushActivity{ChannelID: &group, ExcludeHuman: "sender"}
	if err = f.PublishActivity(context.Background(), activity); err != nil {
		t.Fatal(err)
	}
	got := read("reader-a", topicA)
	if len(got) != before+1 {
		t.Fatalf("cat has %d new alerts, want 1", len(got)-before)
	}
	last := got[len(got)-1]
	if last["title"] != "meowGram" || last["message"] != "New message" || strings.Contains(strings.ToLower(mustJSON(last)), group) {
		t.Fatal("alert is not the generic one")
	}
	if len(read("reader-b", topicB)) != 0 {
		t.Fatal("a muted person was alerted")
	}

	write(t, f.files.TokenFile, "tk_wrong")
	if err = f.PublishActivity(context.Background(), activity); err != errDelivery {
		t.Fatalf("wrong token: %v", err)
	}
	if len(read("reader-a", topicA)) != before+1 {
		t.Fatal("a refused alert was delivered")
	}
}

func mustJSON(v any) string {
	data, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return string(data)
}
