package chat

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"strings"
	"time"

	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"

	"github.com/gorilla/websocket"
)

const (
	// Maximum duration permitted to write a message to the socket peer.
	writeWait = 10 * time.Second

	// Maximum duration permitted to wait for the next pong message from the peer.
	pongWait = 60 * time.Second

	// Period for sending ping frames to peer; must be less than pongWait.
	pingPeriod = (pongWait * 9) / 10

	// Maximum permitted message size from client (512 KB).
	maxMessageSize = 512 * 1024

	// Client send channel buffer size to absorb traffic bursts without dropping frames.
	sendBufferSize = 256
)

// CloseRevoked tells the app that it was removed from the group, so it must not
// reconnect to it (4000-4999 is the range RFC 6455 leaves to applications).
const CloseRevoked = 4403

var errInvalidPayload = errors.New("invalid message payload")

// parseInbound returns the text of one inbound frame for a socket bound to bound.
// A frame can name its conversation but can never choose another one. Older lounge
// apps send bare text or only text_content, so on a lounge socket text that merely
// looks like JSON is still a chat message; anything that mentions a conversation,
// and everything on a group socket that starts like an object, must be well formed.
func parseInbound(payload []byte, bound *string) (string, error) {
	text := strings.TrimSpace(string(payload))
	if !strings.HasPrefix(text, "{") {
		return text, nil
	}
	var fields map[string]json.RawMessage
	err := json.Unmarshal(payload, &fields)
	raw, named := fields["channel_id"]
	strict := bound != nil || named || (err != nil && strings.Contains(text, `"channel_id"`))
	var content string
	if err != nil || json.Unmarshal(fields["text_content"], &content) != nil || content == "" {
		if strict {
			return "", errInvalidPayload
		}
		return text, nil
	}
	if named {
		var channel *string
		if json.Unmarshal(raw, &channel) != nil {
			return "", errInvalidPayload
		}
		if channel != nil {
			id, err := repository.ParseChannel(*channel)
			if err != nil {
				return "", errInvalidPayload
			}
			channel = &id
		}
		if scopeKey(channel) != scopeKey(bound) {
			return "", errInvalidPayload
		}
	}
	return content, nil
}

// Client mediates communication between an authenticated peer's WebSocket connection and the Hub.
type Client struct {
	hub     *Hub
	conn    *websocket.Conn
	send    chan *model.WSMessage
	user    *model.User
	msgRepo *repository.MessageRepository
	service *MessageService
	logger  *slog.Logger

	channel *string       // bound for the life of the socket; nil is the lounge
	quit    chan struct{} // closed by the Hub when access is revoked
}

func (c *Client) scope() string { return scopeKey(c.channel) }

// cancel stops the writer without flushing its queue. Only called from Hub.Run,
// at most once, because the client is unregistered in the same step.
func (c *Client) cancel() {
	if c.quit != nil {
		close(c.quit)
	}
	if c.conn != nil {
		// A writer blocked on a stalled peer cannot notice quit; cut it off.
		time.AfterFunc(time.Second, func() { _ = c.conn.Close() })
	}
}

func (c *Client) revoked() bool {
	select {
	case <-c.quit:
		return true
	default:
		return false
	}
}

// NewClient binds a connection to one conversation (nil: the lounge).
func NewClient(
	hub *Hub,
	conn *websocket.Conn,
	user *model.User,
	msgRepo *repository.MessageRepository,
	service *MessageService,
	logger *slog.Logger,
	channel *string,
) *Client {
	return &Client{
		hub:     hub,
		conn:    conn,
		send:    make(chan *model.WSMessage, sendBufferSize),
		user:    user,
		msgRepo: msgRepo,
		service: service,
		logger:  logger,
		channel: channel,
		quit:    make(chan struct{}),
	}
}

// ReadPump continuously pumps messages from the WebSocket connection to the Hub.
//
// Concurrency Architecture:
// The application runs one ReadPump per client in its own dedicated goroutine.
// To satisfy the strict "Persistence Before Broadcast" mandate, incoming messages
// are synchronously committed to PostgreSQL before being dispatched to the Hub's Broadcast channel.
// If the database write fails, the message is dropped and NOT broadcasted to peers.
func (c *Client) ReadPump() {
	defer func() {
		// Signal Hub to unregister client and close connection upon reader termination.
		// UnregisterClient never blocks once the Hub has shut down.
		c.hub.UnregisterClient(c)
		c.conn.Close()
	}()

	c.conn.SetReadLimit(maxMessageSize)
	_ = c.conn.SetReadDeadline(time.Now().Add(pongWait))
	c.conn.SetPongHandler(func(string) error {
		_ = c.conn.SetReadDeadline(time.Now().Add(pongWait))
		return nil
	})

	for {
		messageType, payload, err := c.conn.ReadMessage()
		if err != nil {
			if websocket.IsUnexpectedCloseError(err, websocket.CloseGoingAway, websocket.CloseNormalClosure) {
				c.logger.Warn("WebSocket closed unexpectedly",
					"error", err,
					"sub", c.user.AutheliaSub,
					"username", c.user.Username,
				)
			} else {
				c.logger.Info("WebSocket closed normally",
					"sub", c.user.AutheliaSub,
					"username", c.user.Username,
				)
			}
			break
		}

		// Keep transport decoding here; even ignored binary/empty frames consume
		// the same attempt budget as before the service extraction.
		textContent := ""
		if messageType == websocket.TextMessage {
			textContent, err = parseInbound(payload, c.channel)
		}
		if err == nil {
			_, err = c.service.SendTo(context.Background(), c.user.AutheliaSub, c.user.Username, textContent, c.channel)
		} else if budget := c.service.Attempt(c.user.AutheliaSub); budget != nil {
			err = budget
		}
		switch {
		case err == nil, errors.Is(err, ErrEmptyMessage):
			continue
		case errors.Is(err, ErrMessageRateLimited):
			c.sendError("Message rate limit reached. Please wait before sending again.")
		case errors.Is(err, ErrMessageTooLong):
			c.sendError("Message too long: the limit is 4000 characters.")
		case errors.Is(err, errInvalidPayload):
			c.sendError("Message not sent: it was not addressed to this conversation.")
		case errors.Is(err, repository.ErrConversationForbidden), errors.Is(err, ErrBroadcastStopped):
			return
		default:
			c.logger.Error("Failed to persist message to PostgreSQL; aborting broadcast", "error", err, "sub", c.user.AutheliaSub)
			c.sendError("Message delivery failed: could not persist to database.")
		}
	}
}

// sendError queues an error frame for this client only.
func (c *Client) sendError(text string) {
	c.hub.SendTo(c, &model.WSMessage{
		Type:        "error",
		ChannelID:   c.channel,
		TextContent: text,
		CreatedAt:   time.Now().UTC(),
	})
}

// WritePump continuously drains the client's send channel and pushes messages to the WebSocket.
//
// Concurrency Architecture:
// A dedicated WritePump goroutine ensures all writes to the underlying WebSocket connection
// are strictly serialized. Gorilla WebSocket connections do not permit concurrent writes.
// This goroutine also handles periodic heartbeat ping frames.
func (c *Client) WritePump() {
	ticker := time.NewTicker(pingPeriod)
	defer func() {
		ticker.Stop()
		c.conn.Close()
	}()

	for {
		select {
		case <-c.quit:
			_ = c.conn.SetWriteDeadline(time.Now().Add(writeWait))
			_ = c.conn.WriteMessage(websocket.CloseMessage, websocket.FormatCloseMessage(CloseRevoked, "removed from conversation"))
			return
		case message, ok := <-c.send:
			// select picks at random when both are ready: revocation always wins.
			if c.revoked() {
				continue
			}
			_ = c.conn.SetWriteDeadline(time.Now().Add(writeWait))
			if !ok {
				// The Hub closed the channel during unregistration
				_ = c.conn.WriteMessage(websocket.CloseMessage, []byte{})
				return
			}

			// Encode message envelope to JSON format
			data, err := json.Marshal(message)
			if err != nil {
				c.logger.Error("Failed to marshal WSMessage to JSON", "error", err)
				continue
			}

			w, err := c.conn.NextWriter(websocket.TextMessage)
			if err != nil {
				return
			}
			_, _ = w.Write(data)

			// Flush any additional queued messages into the same write buffer to optimize network I/O
			n := len(c.send)
			for i := 0; i < n && !c.revoked(); i++ {
				extraMsg, open := <-c.send
				if !open {
					break
				}
				extraData, err := json.Marshal(extraMsg)
				if err == nil {
					_, _ = w.Write([]byte{'\n'})
					_, _ = w.Write(extraData)
				}
			}

			if err := w.Close(); err != nil {
				return
			}

		case <-ticker.C:
			// Send periodic WebSocket ping frame to keep NAT/firewalls and browser state alive
			_ = c.conn.SetWriteDeadline(time.Now().Add(writeWait))
			if err := c.conn.WriteMessage(websocket.PingMessage, nil); err != nil {
				return
			}
		}
	}
}

// SendHistory loads recent persisted messages from PostgreSQL and queues them for
// this client via the Hub. Call it after the client has been registered.
//
// It returns repository.ErrConversationForbidden if the user is no longer a
// member. The check runs after registration on purpose: a removal that commits
// before it is seen here, and one that commits later finds the socket in the Hub.
// The caller must not start the pumps on that error.
func (c *Client) SendHistory(ctx context.Context, limit int) error {
	principal := repository.SendPrincipal{Kind: "human", ID: c.user.AutheliaSub}
	messages, err := c.msgRepo.GetRecentChannel(ctx, principal, c.channel, limit)
	if err != nil && (c.channel != nil || errors.Is(err, repository.ErrConversationForbidden)) {
		return err
	}
	if err != nil {
		c.logger.Warn("Failed to load message history for client", "error", err)
		return nil
	}

	for _, msg := range messages {
		envelope := &model.WSMessage{
			Type:        "history",
			ID:          msg.ID,
			SenderID:    msg.SenderID,
			SenderKind:  msg.SenderKind,
			Username:    msg.Username,
			TextContent: msg.TextContent,
			CreatedAt:   msg.CreatedAt,
			ChannelID:   msg.ChannelID,
			Media:       msg.Media,
		}

		if !c.hub.SendTo(c, envelope) {
			return nil
		}
	}
	return nil
}
