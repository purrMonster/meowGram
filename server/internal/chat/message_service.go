package chat

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

// MaxTextRunes is shared by all message transports.
const MaxTextRunes = 4000

var (
	ErrEmptyMessage       = errors.New("empty message")
	ErrMessageTooLong     = errors.New("message exceeds 4000 characters")
	ErrMessageRateLimited = errors.New("message rate limit reached")
	ErrMessagePersistence = errors.New("message persistence failed")
	ErrBroadcastStopped   = errors.New("message committed but broadcast hub stopped")
)

// MessageStore returns only after the message has committed.
type MessageStore interface {
	Create(context.Context, string, string, string) (*model.Message, error)
}

// ScopedMessageStore commits into one group after checking current membership.
type ScopedMessageStore interface {
	CreateScoped(context.Context, repository.SendPrincipal, string, *string) (*model.Message, error)
}

type MessagePublisher interface {
	Publish(*model.WSMessage) bool
}

type MessageBudget interface {
	Allow(string) (bool, time.Duration)
}

// MessageRateError exposes the delay for future HTTP Retry-After responses.
type MessageRateError struct{ RetryAfter time.Duration }

func (e *MessageRateError) Error() string { return ErrMessageRateLimited.Error() }
func (e *MessageRateError) Unwrap() error { return ErrMessageRateLimited }

// MessageService owns validation, the shared principal budget, commit and
// publication. The Hub retains fan-out and coalesced, content-free push delivery.
// All transports must use the same budget instance, including across reconnects.
type MessageService struct {
	store     MessageStore
	publisher MessagePublisher
	budget    MessageBudget
}

func NewMessageService(store MessageStore, publisher MessagePublisher, budget MessageBudget) *MessageService {
	return &MessageService{store: store, publisher: publisher, budget: budget}
}

// Send accepts text and an already authenticated sender. It does not authenticate.
// Attempts consume budget before validation, retaining the WebSocket policy.
// A non-nil message with ErrBroadcastStopped is durable; callers must not treat
// it as a failed insert. Publication does not acknowledge delivery to clients.
func (s *MessageService) Send(ctx context.Context, senderID, username, text string) (*model.Message, error) {
	return s.SendTo(ctx, senderID, username, text, nil)
}

// SendTo is Send for one conversation; nil is the lounge. A sender who is no
// longer a member gets repository.ErrConversationForbidden and nothing is stored.
func (s *MessageService) SendTo(ctx context.Context, senderID, username, text string, channel *string) (*model.Message, error) {
	if err := s.Attempt(senderID); err != nil {
		return nil, err
	}
	text = strings.TrimSpace(text)
	if text == "" {
		return nil, ErrEmptyMessage
	}
	if utf8.RuneCountInString(text) > MaxTextRunes {
		return nil, ErrMessageTooLong
	}
	writeCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	var message *model.Message
	var err error
	if channel == nil {
		message, err = s.store.Create(writeCtx, senderID, username, text)
	} else if scoped, ok := s.store.(ScopedMessageStore); ok {
		message, err = scoped.CreateScoped(writeCtx, repository.SendPrincipal{Kind: "human", ID: senderID, Username: username}, text, channel)
	} else {
		err = errors.New("message store does not support groups")
	}
	if errors.Is(err, repository.ErrConversationForbidden) {
		return nil, err
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrMessagePersistence, err)
	}
	return message, s.publish(message)
}

func (s *MessageService) publish(m *model.Message) error {
	if !s.publisher.Publish(&model.WSMessage{
		Type: "chat", ID: m.ID, SenderID: m.SenderID, SenderKind: m.SenderKind,
		Username: m.Username, TextContent: m.TextContent, CreatedAt: m.CreatedAt,
		ChannelID: m.ChannelID, Media: m.Media,
	}) {
		return ErrBroadcastStopped
	}
	return nil
}

// Attempt spends one unit of the sender's budget, including for a frame that is
// rejected before it reaches a store.
func (s *MessageService) Attempt(senderID string) error {
	if s.budget != nil {
		if allowed, retry := s.budget.Allow("human:" + senderID); !allowed {
			return &MessageRateError{RetryAfter: retry}
		}
	}
	return nil
}
