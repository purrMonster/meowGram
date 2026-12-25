package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"sync"
	"time"

	"meowgram/server/internal/model"
)

const wsTicketLifetime = 30 * time.Second

// WSTicketStore issues short-lived, one-use credentials for browser WebSocket
// handshakes. Only a hash is retained in memory.
type WSTicketStore struct {
	mu      sync.Mutex
	tickets map[[32]byte]wsTicket
}

type wsTicket struct {
	user      *model.User
	channel   string // empty for the lounge
	expiresAt time.Time
}

func NewWSTicketStore() *WSTicketStore {
	return &WSTicketStore{tickets: make(map[[32]byte]wsTicket)}
}

// Issue binds the ticket to one conversation (nil: the lounge). The binding is
// fixed here; nothing in the WebSocket URL can change it.
func (s *WSTicketStore) Issue(user *model.User, channel *string) (string, error) {
	if user == nil {
		return "", errors.New("cannot issue a WebSocket ticket without a user")
	}
	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	token := base64.RawURLEncoding.EncodeToString(raw[:])
	digest := sha256.Sum256([]byte(token))
	now := time.Now()

	s.mu.Lock()
	defer s.mu.Unlock()
	for key, ticket := range s.tickets {
		if !ticket.expiresAt.After(now) {
			delete(s.tickets, key)
		}
	}
	if len(s.tickets) >= 10000 {
		return "", errors.New("WebSocket ticket capacity reached")
	}
	userCopy := *user
	ticket := wsTicket{user: &userCopy, expiresAt: now.Add(wsTicketLifetime)}
	if channel != nil {
		ticket.channel = *channel
	}
	s.tickets[digest] = ticket
	return token, nil
}

// Consume atomically invalidates a ticket whether it is valid or expired.
// It returns the user and the bound conversation (nil: the lounge).
func (s *WSTicketStore) Consume(token string) (*model.User, *string, bool) {
	if token == "" {
		return nil, nil, false
	}
	digest := sha256.Sum256([]byte(token))
	s.mu.Lock()
	defer s.mu.Unlock()
	ticket, ok := s.tickets[digest]
	delete(s.tickets, digest)
	if !ok || !ticket.expiresAt.After(time.Now()) {
		return nil, nil, false
	}
	userCopy := *ticket.user
	if ticket.channel == "" {
		return &userCopy, nil, true
	}
	channel := ticket.channel
	return &userCopy, &channel, true
}

// Invalidate drops a user's outstanding tickets for one group.
func (s *WSTicketStore) Invalidate(channel, sub string) {
	if channel == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for key, ticket := range s.tickets {
		if ticket.channel == channel && ticket.user.AutheliaSub == sub {
			delete(s.tickets, key)
		}
	}
}
