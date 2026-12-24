package handler

import (
	"context"
	"errors"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/repository"
)

// RevokingStore cuts live access as part of removing someone from a group. The
// request is answered only after their tickets are void and their sockets closed.
type RevokingStore struct {
	ConversationStore
	Tickets *auth.WSTicketStore
	Hub     *chat.Hub
}

func (s RevokingStore) ChangeMember(ctx context.Context, actor, id string, target repository.PrincipalRef, add bool) error {
	err := s.ConversationStore.ChangeMember(ctx, actor, id, target, add)
	// A refused request changed nothing. Any other error may hide a commit whose
	// acknowledgement was lost; closing sockets then only costs a reconnect.
	refused := errors.Is(err, repository.ErrConversationForbidden) || errors.Is(err, repository.ErrConversationInput)
	if add || refused || target.Kind != "human" {
		return err // bots have no sockets
	}
	// Removing the last human needs nothing more: only human members hold sockets,
	// so the person removed is the only one who can have any.
	if channel, parseErr := repository.ParseChannel(id); parseErr == nil {
		s.Tickets.Invalidate(channel, target.ID)
		s.Hub.Revoke(channel, target.ID)
	}
	return err
}
