package chat

import (
	"context"
	"errors"
	"fmt"
	"time"
	"unicode/utf8"

	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
)

type MediaMessageStore interface {
	CreateMedia(context.Context, repository.SendPrincipal, string, *string, func(*model.Media) string) (*model.Message, bool, error)
}

// MediaText is the message text that goes with a photo or video. Apps and bots
// that know nothing about media show it as is.
func MediaText(m *model.Media) string {
	text := "📷 Photo"
	if m.Kind == "video" {
		text = "🎬 Video"
	}
	if m.Caption != "" {
		text += ": " + m.Caption
	}
	return text
}

// ValidCaption reports whether a message with this caption stays within the limit.
func ValidCaption(caption string) bool {
	return utf8.ValidString(caption) && utf8.RuneCountInString(MediaText(&model.Media{Caption: caption})) <= MaxTextRunes
}

// SendMedia posts a stored upload once, however often it is called. The caller
// has already spent the sender's budget. As with Send, a message together with
// ErrBroadcastStopped is durable.
func (s *MessageService) SendMedia(ctx context.Context, senderID, username, uploadID string, channel *string) (*model.Message, error) {
	store, ok := s.store.(MediaMessageStore)
	if !ok {
		return nil, ErrMessagePersistence
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	message, posted, err := store.CreateMedia(ctx, repository.SendPrincipal{Kind: "human", ID: senderID, Username: username}, uploadID, channel, MediaText)
	if errors.Is(err, repository.ErrConversationForbidden) {
		return nil, err
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrMessagePersistence, err)
	}
	if !posted {
		return message, nil
	}
	return message, s.publish(message)
}
