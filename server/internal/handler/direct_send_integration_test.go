package handler

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

func TestBotSendsToOnePerson(t *testing.T) {
	// Every look at the clock is a minute later, so no budget runs out.
	var minutes atomic.Int64
	f := newScopedBotFixture(t, func() time.Time { return time.Unix(minutes.Add(60), 0) }, 1000, 1000, 2000, 2000)
	body := `{"text_content":"water the plants","recipient":"scoped-human"}`
	first := f.request("POST", "/api/messages", "reminder-1", body)
	var message model.Message
	if err := json.Unmarshal(first.Body.Bytes(), &message); err != nil || first.Code != 201 || message.ChannelID == nil || *message.ChannelID != f.channel {
		t.Fatalf("status=%d body=%s", first.Code, first.Body)
	}
	if replay := f.request("POST", "/api/messages", "reminder-1", body); replay.Code != 201 || replay.Body.String() != first.Body.String() {
		t.Fatalf("replay status=%d body=%s", replay.Code, replay.Body)
	}
	if n := f.publications.Load(); n != 1 {
		t.Fatalf("published %d times", n)
	}
	leave := func() {
		if err := f.conversations.ChangeMember(context.Background(), "scoped-human", f.channel, repository.PrincipalRef{Kind: "human", ID: "scoped-human"}, false); err != nil {
			t.Fatal(err)
		}
	}
	for _, tc := range []struct {
		name, key, body, code string
		status                int
		before                func()
	}{
		{"same key, other text", "reminder-1", `{"text_content":"changed","recipient":"scoped-human"}`, "idempotency_conflict", 409, nil},
		// A missing person must never turn a private message into a lounge message.
		{"null recipient", "k1", `{"text_content":"x","recipient":null}`, "invalid_request", 400, nil},
		{"empty recipient", "k2", `{"text_content":"x","recipient":""}`, "invalid_request", 400, nil},
		{"recipient and channel", "k3", `{"text_content":"x","recipient":"scoped-human","channel_id":"` + f.channel + `"}`, "invalid_request", 400, nil},
		{"recipient and lounge", "k4", `{"text_content":"x","recipient":"scoped-human","channel_id":null}`, "invalid_request", 400, nil},
		{"recipient of another type", "k5", `{"text_content":"x","recipient":["scoped-human"]}`, "invalid_body", 400, nil},
		{"empty text", "k6", `{"text_content":" ","recipient":"scoped-human"}`, "invalid_text", 400, nil},
		{"unknown person", "k7", `{"text_content":"x","recipient":"nobody"}`, "recipient_unavailable", 403, nil},
		{"person who left", "k8", `{"text_content":"x","recipient":"scoped-human"}`, "recipient_unavailable", 403, leave},
		{"replay after leaving", "reminder-1", body, "recipient_unavailable", 403, nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if tc.before != nil {
				tc.before()
			}
			w := f.request("POST", "/api/messages", tc.key, tc.body)
			var answer struct{ Error string }
			if err := json.Unmarshal(w.Body.Bytes(), &answer); err != nil || w.Code != tc.status || answer.Error != tc.code {
				t.Fatalf("status=%d body=%s, want %d %s", w.Code, w.Body, tc.status, tc.code)
			}
		})
	}
	if n := f.publications.Load(); n != 1 {
		t.Fatalf("a refused send was published (%d)", n)
	}
	var stored int
	if err := f.db.QueryRow("SELECT count(*) FROM messages").Scan(&stored); err != nil || stored != 1 {
		t.Fatalf("stored=%d err=%v", stored, err)
	}
}

func TestPeopleCannotUseRecipient(t *testing.T) {
	r := httptest.NewRequest("POST", "/api/messages", strings.NewReader(`{"text_content":"x","recipient":"someone"}`))
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Idempotency-Key", "k")
	r = r.WithContext(context.WithValue(r.Context(), auth.UserContextKey, &model.User{AutheliaSub: "me", Username: "me"}))
	w := httptest.NewRecorder()
	// No service: the request must be refused before anything is sent.
	SendHandler(nil, time.Hour).ServeHTTP(w, r)
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "invalid_request") {
		t.Fatalf("status=%d body=%s", w.Code, w.Body)
	}
}
