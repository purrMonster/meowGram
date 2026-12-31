package chat

import (
	"context"
	"log/slog"
	"sync"
	"time"

	"meowgram/server/internal/model"
)

const (
	// PushTitle and PushBody are the whole visible alert, for every conversation:
	// no text, sender, group name, id or member count. Web Push alone says more
	// (who wrote, what, and where), because its payload is encrypted for the
	// device; ntfy.sh and Google could read what the other providers send.
	PushTitle = "meowGram"
	PushBody  = "New message"

	// DefaultPushInterval spaces alerts for one conversation.
	DefaultPushInterval = 30 * time.Second

	pushTimeout = 30 * time.Second
	// pushParallel bounds provider work across all conversations.
	pushParallel = 4
)

// PushActivity says that something new was sent. It is for choosing recipients
// only: a provider must not put any of it in an alert, except Web Push (see
// PushTitle), which carries ChannelID to open the chat.
type PushActivity struct {
	ChannelID *string // nil is the lounge
	// ExcludeHuman is the only human sender since the last alert. It is empty for
	// a bot, or when several people wrote, because each should hear of the others.
	ExcludeHuman string
}

// PushPublisher alerts everyone who may currently read the conversation, has not
// muted it and is not excluded. Implementations look recipients up immediately
// before each attempt, so a removal or mute applies to alerts not yet sent.
type PushPublisher interface {
	PublishActivity(ctx context.Context, activity PushActivity) error
}

// PushProviders alerts through several independent providers at once: a failing or
// slow one neither stops nor delays the others.
type PushProviders struct {
	Logger    *slog.Logger
	Providers map[string]PushPublisher
}

func (p PushProviders) PublishActivity(ctx context.Context, activity PushActivity) error {
	var wait sync.WaitGroup
	for name, provider := range p.Providers {
		wait.Add(1)
		go func() {
			defer wait.Done()
			if err := provider.PublishActivity(ctx, activity); err != nil {
				p.Logger.Error("Push provider failed", "provider", name, "error", err)
			}
		}()
	}
	wait.Wait()
	return nil
}

// pushScheduler sends the first alert of a conversation at once, then at most one
// per interval with a trailing alert if more was sent meanwhile. Conversations
// are independent, so a busy group cannot hold back another.
type pushScheduler struct {
	publisher PushPublisher
	interval  time.Duration
	logger    *slog.Logger
	slots     chan struct{}

	mu      sync.Mutex
	pending map[string]*PushActivity // key present: a goroutine owns the conversation
}

func newPushScheduler(publisher PushPublisher, interval time.Duration, logger *slog.Logger) *pushScheduler {
	return &pushScheduler{
		publisher: publisher, interval: interval, logger: logger,
		slots: make(chan struct{}, pushParallel), pending: map[string]*PushActivity{},
	}
}

// signal never blocks; the Hub calls it.
func (s *pushScheduler) signal(ctx context.Context, message *model.WSMessage) {
	if s.publisher == nil {
		return
	}
	next := &PushActivity{ChannelID: message.ChannelID}
	if message.SenderKind != "bot" {
		next.ExcludeHuman = message.SenderID
	}
	key := scopeKey(message.ChannelID)
	s.mu.Lock()
	defer s.mu.Unlock()
	waiting, running := s.pending[key]
	if waiting != nil && waiting.ExcludeHuman != next.ExcludeHuman {
		next.ExcludeHuman = ""
	}
	s.pending[key] = next
	if !running {
		go s.run(ctx, key)
	}
}

// run owns one conversation until an interval passes with nothing new.
func (s *pushScheduler) run(ctx context.Context, key string) {
	for {
		s.mu.Lock()
		activity := s.pending[key]
		if activity == nil {
			delete(s.pending, key)
			s.mu.Unlock()
			return
		}
		s.pending[key] = nil
		s.mu.Unlock()

		select {
		case s.slots <- struct{}{}:
		case <-ctx.Done():
			return
		}
		sendCtx, cancel := context.WithTimeout(ctx, pushTimeout)
		err := s.publisher.PublishActivity(sendCtx, *activity)
		cancel()
		<-s.slots
		if err != nil {
			s.logger.Error("Failed to send push alert", "error", err)
		}

		select {
		case <-time.After(s.interval):
		case <-ctx.Done():
			return
		}
	}
}
