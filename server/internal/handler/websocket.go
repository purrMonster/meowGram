package handler

import (
	"errors"
	"log/slog"
	"net/http"
	"time"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/config"
	"meowgram/server/internal/repository"

	"github.com/gorilla/websocket"
)

// WebSocketHandler consumes a one-use ticket, upgrades the connection, registers
// the client with the Hub, and launches dedicated ReadPump and WritePump goroutines.
func WebSocketHandler(
	hub *chat.Hub,
	msgRepo *repository.MessageRepository,
	tickets *auth.WSTicketStore,
	cfg *config.Config,
	logger *slog.Logger,
) http.HandlerFunc {
	messages := hub.MessageService(msgRepo)
	upgrader := websocket.Upgrader{
		ReadBufferSize:  1024,
		WriteBufferSize: 1024,
		CheckOrigin: func(r *http.Request) bool {
			origin := r.Header.Get("Origin")
			allowed := cfg.IsAllowedOrigin(origin)
			if !allowed {
				logger.Warn("WebSocket handshake rejected by CORS origin contract",
					"origin", origin,
					"remote_addr", r.RemoteAddr,
				)
			}
			return allowed
		},
	}

	return func(w http.ResponseWriter, r *http.Request) {
		// The access token is exchanged for a short-lived, one-use ticket at the
		// authenticated REST endpoint. Only that ticket appears in the WS URL.
		user, channel, valid := tickets.Consume(r.URL.Query().Get("ticket"))
		if !valid || user == nil {
			http.Error(w, "Unauthorized: valid WebSocket ticket required", http.StatusUnauthorized)
			return
		}

		// Membership may have changed since the ticket was issued.
		principal := repository.SendPrincipal{Kind: "human", ID: user.AutheliaSub}
		if channel != nil {
			if err := msgRepo.CanRead(r.Context(), principal, channel); err != nil {
				conversationError(w, err)
				return
			}
		}

		// 2. Perform HTTP to WebSocket protocol upgrade
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			logger.Error("Failed to upgrade WebSocket connection",
				"error", err,
				"remote_addr", r.RemoteAddr,
				"sub", user.AutheliaSub,
			)
			return
		}

		logger.Info("WebSocket peer upgraded and verified",
			"remote_addr", r.RemoteAddr,
			"sub", user.AutheliaSub,
			"username", user.Username,
		)

		// 3. Instantiate Client and register with the Broadcast Hub
		client := chat.NewClient(hub, conn, user, msgRepo, messages, logger, channel)
		if !hub.RegisterClient(client) {
			// Hub has stopped: the server is shutting down.
			_ = conn.Close()
			return
		}

		// 4. Stream recent message history to this newly connected client
		// and re-check membership now that a removal can find the socket.
		if err := client.SendHistory(r.Context(), 50); err != nil {
			hub.UnregisterClient(client)
			_ = conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(closeCode(err), ""), time.Now().Add(time.Second))
			_ = conn.Close()
			return
		}

		// 5. Concurrency Model: Spawn isolated read and write pumps
		// WritePump serializes all outgoing messages and ping heartbeats
		go client.WritePump()

		// ReadPump executes in its own goroutine, listening for client input and persisting to PostgreSQL
		go client.ReadPump()
	}
}

// closeCode separates "you were removed" from a fault the app should retry.
func closeCode(err error) int {
	if errors.Is(err, repository.ErrConversationForbidden) {
		return chat.CloseRevoked
	}
	return websocket.CloseTryAgainLater
}
