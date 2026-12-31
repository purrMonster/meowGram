package handler

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"

	"meowgram/server/internal/repository"
)

type shareFixture struct {
	*mediaFixture
}

func newShareFixture(t *testing.T) *shareFixture {
	t.Helper()
	f := &shareFixture{newMediaFixture(t)}
	share := &Share{Keys: repository.NewShareKeyRepository(f.db), Chats: f.store, Media: f.media, Logger: f.media.Logger}
	share.Register(f.mux, f.as, func(next http.Handler) http.Handler { return next })
	return f
}

func (f *shareFixture) key(user string) string {
	f.t.Helper()
	status, data := f.call(user, "POST", ShareKeyPath, "")
	var out struct{ Key string }
	if status != 201 || json.Unmarshal(data, &out) != nil || !strings.HasPrefix(out.Key, "mgs_") || len(out.Key) < 40 {
		f.t.Fatalf("key: %d", status)
	}
	return out.Key
}

// use sends what the Shortcut sends.
func (f *shareFixture) use(key, method, path, chat string, body []byte) (int, map[string]any) {
	f.t.Helper()
	r, _ := http.NewRequest(method, f.url+path, bytes.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+key)
	if chat != "" {
		r.Header.Set(shareChatHeader, url.PathEscape(chat))
	}
	res, err := http.DefaultClient.Do(r)
	if err != nil {
		f.t.Fatal(err)
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(res.Body)
	out := map[string]any{}
	_ = json.Unmarshal(data, &out)
	return res.StatusCode, out
}

func (f *shareFixture) chats(key string) []string {
	f.t.Helper()
	status, out := f.use(key, "GET", SharePath+"/chats", "", nil)
	list, _ := out["chats"].([]any)
	if status != 200 || len(list) == 0 {
		f.t.Fatalf("chats: %d %v", status, out)
	}
	var names []string
	for _, n := range list {
		names = append(names, n.(string))
	}
	return names
}

func (f *shareFixture) named(user, name string) string {
	f.t.Helper()
	c, _, err := f.store.Create(context.Background(), user, &name, []repository.PrincipalRef{{Kind: "human", ID: "ben"}}, false)
	if err != nil {
		f.t.Fatal(err)
	}
	return *c.ChannelID
}

func TestShortcutPostsToTheChosenChat(t *testing.T) {
	f := newShareFixture(t)
	key := f.key("ann")
	cats := f.named("ann", "Çats & 🐈 100%")
	if names := f.chats(key); len(names) != 3 || !slices.Contains(names, "The lounge") || !slices.Contains(names, "ben") || !slices.Contains(names, "Çats & 🐈 100%") {
		t.Fatalf("chats %q", names)
	}
	ben, _ := f.dial(f.groupTicket("ben"), "")
	for chat, want := range map[string]any{"The lounge": nil, "ben": f.group, "Çats & 🐈 100%": cats} {
		status, sent := f.use(key, "POST", SharePath, chat, testPhoto)
		if status != 201 || sent["channel_id"] != want || sent["text_content"] != "📷 Photo" || sent["sender_id"] != "ann" || sent["id"] == "" {
			t.Fatalf("%s: %d %v", chat, status, sent)
		}
	}
	f.until(ben, "📷 Photo")
	if status, sent := f.use(key, "POST", SharePath, "The lounge", testVideo); status != 201 || sent["text_content"] != "🎬 Video" {
		t.Fatalf("video: %d %v", status, sent)
	}
}

func TestShortcutKeyOpensNothingElse(t *testing.T) {
	f := newShareFixture(t)
	key := f.key("ann")
	// Not another person's chat, not even by name.
	f.named("ann", "Bens and Anns")
	for chat, want := range map[string]int{"nowhere": 404, "": 400} {
		if status, out := f.use(key, "POST", SharePath, chat, testPhoto); status != want || out["message"] == nil {
			t.Fatalf("%q: %d %v", chat, status, out)
		}
	}
	if status, _ := f.use(f.key("eve"), "POST", SharePath, "Bens and Anns", testPhoto); status != 404 {
		t.Fatalf("outsider got %d", status)
	}
	for body, want := range map[string]int{"<svg/>": 415, "": 415, string(testPhoto) + strings.Repeat("p", 10_000): 413} {
		if status, out := f.use(key, "POST", SharePath, "The lounge", []byte(body)); status != want || out["message"] == nil || out["id"] != nil {
			t.Fatalf("want %d: %d %v", want, status, out)
		}
	}
	for _, bad := range []string{"", "mgs_", "mgs_wrong", key + "x", strings.TrimPrefix(key, "mgs_")} {
		if status, out := f.use(bad, "GET", SharePath+"/chats", "", nil); status != 401 || out["chats"] != nil {
			t.Fatalf("bad key: %d", status)
		}
	}
	// The database holds nothing that would work as a key.
	var plain int
	if err := f.db.QueryRow(`SELECT count(*) FROM share_keys WHERE position(convert_to($1,'UTF8') in key_hash)>0`, key).Scan(&plain); err != nil || plain != 0 {
		t.Fatalf("%d %v", plain, err)
	}
}

func TestShareKeyEnds(t *testing.T) {
	f := newShareFixture(t)
	if status, _ := f.call("ann", "GET", ShareKeyPath, ""); status != 404 {
		t.Fatalf("before: %d", status)
	}
	first := f.key("ann")
	second := f.key("ann")
	works := func(key string) bool {
		status, _ := f.use(key, "GET", SharePath+"/chats", "", nil)
		return status == 200
	}
	if works(first) || !works(second) {
		t.Fatal("a new key must end the old one")
	}
	status, data := f.call("ann", "GET", ShareKeyPath, "")
	if status != 200 || strings.Contains(string(data), "mgs_") || strings.Contains(string(data), `"last_used_at":null`) {
		t.Fatalf("status %d %s", status, data)
	}
	// Another person's key is not touched.
	other := f.key("ben")
	if status, _ := f.call("ann", "DELETE", ShareKeyPath, ""); status != 204 || works(second) || !works(other) {
		t.Fatal("turning it off")
	}
	if _, err := f.db.Exec(`UPDATE share_keys SET created_at=now()-interval '366 days'`); err != nil {
		t.Fatal(err)
	}
	if works(other) {
		t.Fatal("a key must end after a year")
	}
	if status, _ := f.call("ben", "GET", ShareKeyPath, ""); status != 404 {
		t.Fatalf("expired: %d", status)
	}
}

func TestChatsThatLookAlikeAreToldApart(t *testing.T) {
	f := newShareFixture(t)
	key := f.key("ann")
	one, two := f.named("ann", "Family"), f.named("ann", "Family")
	f.named("ann", "The lounge")
	names := f.chats(key)
	if slices.Contains(names, "Family") || !slices.Contains(names, "The lounge") {
		t.Fatalf("%q", names)
	}
	for _, id := range []string{one, two} {
		if status, sent := f.use(key, "POST", SharePath, "Family ("+id[:8]+")", testPhoto); status != 201 || sent["channel_id"] != id {
			t.Fatalf("%d %v", status, sent)
		}
	}
	if status, sent := f.use(key, "POST", SharePath, "The lounge", testPhoto); status != 201 || sent["channel_id"] != nil {
		t.Fatalf("%d %v", status, sent)
	}
	if status, _ := f.use(key, "POST", SharePath, "Family", testPhoto); status != 404 {
		t.Fatalf("ambiguous name: %d", status)
	}
}
