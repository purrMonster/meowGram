package chat

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"meowgram/server/internal/model"
)

type pushFunc func(context.Context, PushActivity) error

func (f pushFunc) PublishActivity(ctx context.Context, a PushActivity) error { return f(ctx, a) }

func waitFor(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(3 * time.Second); !ok(); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("timed out: " + what)
		}
	}
}

func sent(channel *string, kind, sub string) *model.WSMessage {
	return &model.WSMessage{Type: "chat", ChannelID: channel, SenderKind: kind, SenderID: sub}
}

func TestPushTrailingAlertKeepsMixedSendersEligible(t *testing.T) {
	for _, tc := range []struct {
		name    string
		burst   []*model.WSMessage
		exclude string
	}{
		{"one person", []*model.WSMessage{sent(nil, "human", "a"), sent(nil, "human", "a")}, "a"},
		{"two people", []*model.WSMessage{sent(nil, "human", "a"), sent(nil, "human", "b"), sent(nil, "human", "b")}, ""},
		{"person then bot", []*model.WSMessage{sent(nil, "human", "a"), sent(nil, "bot", "a")}, ""},
		{"bot then person", []*model.WSMessage{sent(nil, "bot", "x"), sent(nil, "human", "a")}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			pub := &fakePublisher{}
			s := newPushScheduler(pub, 50*time.Millisecond, quietLogger())
			s.signal(ctx, sent(nil, "human", "first"))
			waitFor(t, "leading alert", func() bool { return pub.count() == 1 })
			for _, m := range tc.burst {
				s.signal(ctx, m)
			}
			if pub.count() != 1 {
				t.Fatal("burst was not held back")
			}
			waitFor(t, "trailing alert", func() bool { return pub.count() == 2 })
			// The owner goroutine ends when nothing new arrives; state is bounded.
			waitFor(t, "idle cleanup", func() bool { s.mu.Lock(); defer s.mu.Unlock(); return len(s.pending) == 0 })
			if pub.count() != 2 || pub.calls[0].ExcludeHuman != "first" || pub.calls[1].ExcludeHuman != tc.exclude {
				t.Fatalf("alerts=%+v", pub.calls)
			}
		})
	}
}

func TestPushBusyGroupDoesNotHoldBackAnother(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	busy, quiet := "busy", "quiet"
	release := make(chan struct{})
	defer close(release)
	var mu sync.Mutex
	count := map[string]int{}
	s := newPushScheduler(pushFunc(func(_ context.Context, a PushActivity) error {
		mu.Lock()
		count[scopeKey(a.ChannelID)]++
		mu.Unlock()
		if scopeKey(a.ChannelID) == busy {
			<-release
		}
		return errors.New("provider down")
	}), time.Hour, quietLogger())
	for range 100 {
		s.signal(ctx, sent(&busy, "human", "a"))
	}
	s.signal(ctx, sent(&quiet, "human", "a"))
	waitFor(t, "quiet group alert", func() bool { mu.Lock(); defer mu.Unlock(); return count[quiet] == 1 && count[busy] == 1 })
}

func TestPushProvidersAreIndependent(t *testing.T) {
	ok := &fakePublisher{}
	release := make(chan struct{})
	providers := PushProviders{Logger: quietLogger(), Providers: map[string]PushPublisher{
		"ok":     ok,
		"broken": pushFunc(func(context.Context, PushActivity) error { return errors.New("down") }),
		"slow":   pushFunc(func(context.Context, PushActivity) error { <-release; return nil }),
	}}
	done := make(chan struct{})
	go func() { _ = providers.PublishActivity(context.Background(), PushActivity{}); close(done) }()
	waitFor(t, "healthy provider", func() bool { return ok.count() == 1 })
	close(release)
	<-done
}

// A provider that never answers must not stop messages from reaching sockets.
func TestPushProviderCannotBlockHub(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	hub := NewHub(quietLogger(), pushFunc(func(ctx context.Context, _ PushActivity) error { <-ctx.Done(); return ctx.Err() }))
	go hub.Run(ctx)
	client := newTestClient(hub, "cat", 256)
	hub.RegisterClient(client)
	for range 100 {
		hub.Publish(sent(nil, "human", "peer"))
	}
	got := 0
	timeout := time.After(3 * time.Second)
	for got < 100 {
		select {
		case m := <-client.send:
			if m.Type == "chat" {
				got++
			}
		case <-timeout:
			t.Fatalf("delivered %d of 100", got)
		}
	}
}
