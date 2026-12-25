package auth

import (
	"crypto/sha256"
	"meowgram/server/internal/model"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestWSTicketSingleUseConcurrent(t *testing.T) {
	store := NewWSTicketStore()
	user := &model.User{ID: "id", AutheliaSub: "subject", Username: "cat"}
	ticket, err := store.Issue(user, nil)
	if err != nil {
		t.Fatal(err)
	}
	user.Username = "changed"
	var successes atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 32; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			got, _, ok := store.Consume(ticket)
			if ok {
				successes.Add(1)
				if got.Username != "cat" {
					t.Error("ticket identity was mutated")
				}
			}
		}()
	}
	wg.Wait()
	if successes.Load() != 1 {
		t.Fatalf("consumed %d times", successes.Load())
	}
}

func TestWSTicketExpiryAndInvalidInput(t *testing.T) {
	store := NewWSTicketStore()
	if _, err := store.Issue(nil, nil); err == nil {
		t.Fatal("nil identity accepted")
	}
	for _, value := range []string{"", "unknown"} {
		if _, _, ok := store.Consume(value); ok {
			t.Fatal("invalid ticket accepted")
		}
	}
	token, err := store.Issue(&model.User{ID: "id"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	key := sha256.Sum256([]byte(token))
	entry := store.tickets[key]
	entry.expiresAt = time.Now().Add(-time.Second)
	store.tickets[key] = entry
	if _, _, ok := store.Consume(token); ok {
		t.Fatal("expired ticket accepted")
	}
	if len(store.tickets) != 0 {
		t.Fatal("expired ticket retained")
	}
}

func TestWSTicketBindsConversationAndInvalidatesOnlyItsMember(t *testing.T) {
	store := NewWSTicketStore()
	group, other := "10000000-0000-0000-0000-000000000001", "10000000-0000-0000-0000-000000000002"
	issue := func(sub string, channel *string) string {
		token, err := store.Issue(&model.User{AutheliaSub: sub}, channel)
		if err != nil {
			t.Fatal(err)
		}
		return token
	}
	removed := issue("cat", &group)
	kept := map[string]*string{issue("cat", nil): nil, issue("cat", &other): &other, issue("peer", &group): &group}
	store.Invalidate(group, "cat")
	store.Invalidate("", "cat") // never a wildcard for the lounge
	if _, _, ok := store.Consume(removed); ok {
		t.Fatal("removed member's ticket survived")
	}
	for token, want := range kept {
		_, got, ok := store.Consume(token)
		if !ok || (got == nil) != (want == nil) || (got != nil && *got != *want) {
			t.Fatalf("unrelated ticket lost or rebound: ok=%v got=%v want=%v", ok, got, want)
		}
	}
}
