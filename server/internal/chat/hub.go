package chat

import (
	"context"
	"log/slog"
	"sort"
	"strings"
	"time"

	"meowgram/server/internal/model"
	"meowgram/server/internal/ratelimit"
)

// directMessage is a frame addressed to a single client (history replay, error notices).
type directMessage struct {
	client  *Client
	message *model.WSMessage
}

// revocation closes one member's sockets for one group.
type revocation struct {
	channel, sub string
	done         chan struct{}
}

// Hub maintains the set of active connected WebSocket clients and serializes
// broadcasting operations across all subscriber channels.
//
// Concurrency Architecture:
// The Hub is a single-goroutine event loop. Only Run touches the clients map and
// only Run closes a client's send channel. Every other goroutine reaches a client
// through the Hub (Broadcast, SendTo), so no goroutine can ever send on a channel
// that the Hub has already closed.
//
// Every client is bound to one conversation when it connects. Chat, presence and
// join/leave notices are only ever delivered within that conversation.
type Hub struct {
	messageLimit *ratelimit.Group
	// Registered active clients.
	clients map[*Client]bool

	// Inbound messages to be broadcasted to all connected clients.
	Broadcast chan *model.WSMessage

	// Register requests from newly upgraded WebSocket clients.
	Register chan *Client

	// Unregister requests from disconnecting or terminated clients.
	Unregister chan *Client

	direct chan directMessage
	revoke chan revocation
	done   chan struct{}

	push   *pushScheduler
	logger *slog.Logger
}

// NewHub initializes and returns a new Hub instance. publisher may be nil, in
// which case push notifications are disabled.
func NewHub(logger *slog.Logger, publisher PushPublisher, limits ...*ratelimit.Group) *Hub {
	var limiter *ratelimit.Group
	if len(limits) > 0 {
		limiter = limits[0]
	}
	return &Hub{
		messageLimit: limiter,
		clients:      make(map[*Client]bool),
		Broadcast:    make(chan *model.WSMessage, 256),
		Register:     make(chan *Client),
		Unregister:   make(chan *Client),
		direct:       make(chan directMessage, 256),
		revoke:       make(chan revocation),
		done:         make(chan struct{}),
		push:         newPushScheduler(publisher, DefaultPushInterval, logger),
		logger:       logger,
	}
}

// SetPushInterval changes the per-conversation alert spacing. Call before Run.
func (h *Hub) SetPushInterval(interval time.Duration) { h.push.interval = interval }

// stopped reports whether Run has returned. Checked first because the buffered
// channels would otherwise accept (and silently strand) frames after shutdown.
func (h *Hub) stopped() bool {
	select {
	case <-h.done:
		return true
	default:
		return false
	}
}

// Done is closed when Run has returned.
func (h *Hub) Done() <-chan struct{} { return h.done }

// MessageService creates a transport-independent sender using this hub's shared
// principal budget. HTTP and WebSocket adapters must share this budget.
func (h *Hub) MessageService(store MessageStore) *MessageService {
	if h.messageLimit == nil {
		return NewMessageService(store, h, nil)
	}
	return NewMessageService(store, h, h.messageLimit)
}

// RegisterClient hands a client to the Hub. It returns false if the Hub has stopped.
func (h *Hub) RegisterClient(c *Client) bool {
	select {
	case h.Register <- c:
		return true
	case <-h.done:
		return false
	}
}

// UnregisterClient removes a client from the Hub. It never blocks after shutdown.
func (h *Hub) UnregisterClient(c *Client) {
	select {
	case h.Unregister <- c:
	case <-h.done:
	}
}

// Publish queues a persisted message for fan-out. It returns false if the Hub has stopped.
func (h *Hub) Publish(msg *model.WSMessage) bool {
	if h.stopped() {
		return false
	}
	select {
	case h.Broadcast <- msg:
		return true
	case <-h.done:
		return false
	}
}

// SendTo queues a frame for a single client. The frame is dropped if the client is
// no longer registered or its buffer is full. It returns false if the Hub has stopped.
func (h *Hub) SendTo(c *Client, msg *model.WSMessage) bool {
	if h.stopped() {
		return false
	}
	select {
	case h.direct <- directMessage{client: c, message: msg}:
		return true
	case <-h.done:
		return false
	}
}

// Revoke closes every socket sub holds for the group and returns once the Hub has
// done so. Frames still queued for those sockets are discarded, not flushed. A
// stopped Hub has already closed every socket.
func (h *Hub) Revoke(channel, sub string) {
	r := revocation{channel: channel, sub: sub, done: make(chan struct{})}
	select {
	case h.revoke <- r:
		<-r.done
	case <-h.done:
	}
}

// Run executes the central event coordination loop for the Hub.
// It must be launched in its own dedicated background goroutine.
func (h *Hub) Run(ctx context.Context) {
	defer close(h.done)
	h.logger.Info("Real-Time Broadcast Hub initialized and running")

	for {
		select {
		// 1. Client Registration
		case client := <-h.Register:
			h.clients[client] = true
			h.logger.Info("Client registered with Hub",
				"sub", client.user.AutheliaSub,
				"username", client.user.Username,
				"active_clients", len(h.clients),
			)
			h.announce(client, "pounced into", "! 🐾")

		// 2. Client Unregistration
		case client := <-h.Unregister:
			if _, ok := h.clients[client]; ok {
				h.remove(client)
				h.logger.Info("Client unregistered from Hub",
					"sub", client.user.AutheliaSub,
					"username", client.user.Username,
					"active_clients", len(h.clients),
				)
				h.announce(client, "slinked away from", ". 💤")
			}

		// Membership removal: the row is already gone, so close what is open.
		case r := <-h.revoke:
			var last *Client
			for client := range h.clients {
				if client.scope() == r.channel && client.user.AutheliaSub == r.sub {
					client.cancel()
					h.remove(client)
					last = client
				}
			}
			close(r.done)
			if last != nil {
				h.announce(last, "slinked away from", ". 💤")
			}

		// 3. Single-client frames (history replay, error notices)
		case d := <-h.direct:
			if _, ok := h.clients[d.client]; ok {
				h.deliver(d.client, d.message)
			}

		// 4. Message Fan-Out / Broadcast
		case message := <-h.Broadcast:
			h.toScope(message.ChannelID, message)
			if message.Type == "chat" {
				h.push.signal(ctx, message)
			}

		// 5. Graceful Shutdown
		case <-ctx.Done():
			h.logger.Info("Shutting down Broadcast Hub; evicting connected clients")
			for client := range h.clients {
				h.remove(client)
			}
			return
		}
	}
}

// deliver performs a non-blocking send; a client whose buffer is full is evicted
// so that a slow consumer can never stall the Hub (backpressure by eviction).
func (h *Hub) deliver(client *Client, message *model.WSMessage) {
	select {
	case client.send <- message:
	default:
		h.logger.Warn("Dropping slow or unresponsive client from Hub",
			"sub", client.user.AutheliaSub,
			"username", client.user.Username,
		)
		h.remove(client)
	}
}

// remove deletes a client and closes its send channel. Only called from Run.
func (h *Hub) remove(client *Client) {
	delete(h.clients, client)
	close(client.send)
}

// announce tells the rest of a client's conversation that it came or went.
func (h *Hub) announce(client *Client, verb, end string) {
	place := " the lounge"
	if client.channel != nil {
		place = " the group"
	}
	h.toScope(client.channel, &model.WSMessage{
		Type:        "system",
		ChannelID:   client.channel,
		Username:    "meowGram System",
		TextContent: client.user.Username + " " + verb + place + end,
		CreatedAt:   time.Now().UTC(),
	})
	h.broadcastPresence(client.channel)
}

func (h *Hub) toScope(channel *string, message *model.WSMessage) {
	scope := scopeKey(channel)
	for client := range h.clients {
		if client.scope() == scope {
			h.deliver(client, message)
		}
	}
}

func (h *Hub) broadcastPresence(channel *string) {
	scope := scopeKey(channel)
	userMap := make(map[string]model.UserPresence)
	for client := range h.clients {
		if client.scope() != scope || client.user == nil {
			continue
		}
		sub := client.user.AutheliaSub
		username := client.user.Username
		if strings.TrimSpace(username) == "" {
			username = sub
		}
		userMap[sub] = model.UserPresence{Username: username, Sub: sub, IsOnline: true}
	}

	users := make([]model.UserPresence, 0, len(userMap))
	for _, u := range userMap {
		users = append(users, u)
	}
	sort.Slice(users, func(i, j int) bool {
		return strings.ToLower(users[i].Username) < strings.ToLower(users[j].Username)
	})

	h.toScope(channel, &model.WSMessage{
		Type:      "presence",
		ChannelID: channel,
		Users:     users,
		CreatedAt: time.Now().UTC(),
	})
}

// scopeKey is the comparable form of a conversation; "" is the lounge.
func scopeKey(channel *string) string {
	if channel == nil {
		return ""
	}
	return *channel
}
