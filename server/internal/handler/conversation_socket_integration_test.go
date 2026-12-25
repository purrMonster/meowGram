package handler

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"meowgram/server/internal/auth"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/config"
	"meowgram/server/internal/model"
	"meowgram/server/internal/repository"
	"meowgram/server/internal/testutil"
)

type socketFixture struct {
	t     *testing.T
	db    *sql.DB
	url   string
	store RevokingStore
	group string
	mux   *http.ServeMux
	hub   *chat.Hub
	as    func(http.Handler) http.Handler
	http  *httptest.Server
}

// Identity comes from a header here; token verification has its own tests. The
// database, tickets, Hub and sockets are real.
func newSocketFixture(t *testing.T) *socketFixture {
	t.Helper()
	db, migration, _ := testutil.Database(t)
	if err := migration.Up(); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO users(authelia_sub,username) VALUES('ann','ann'),('ben','ben'),('eve','eve')"); err != nil {
		t.Fatal(err)
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	hub := chat.NewHub(logger, nil)
	ctx, cancel := context.WithCancel(context.Background())
	go hub.Run(ctx)
	t.Cleanup(func() { cancel(); <-hub.Done() })
	messages := repository.NewMessageRepository(db)
	tickets := auth.NewWSTicketStore()
	store := RevokingStore{ConversationStore: repository.NewConversationRepository(db), Tickets: tickets, Hub: hub}
	as := func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			sub := r.Header.Get("X-Test-User")
			next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), auth.UserContextKey, &model.User{AutheliaSub: sub, Username: sub})))
		})
	}
	mux := http.NewServeMux()
	mux.Handle("POST /api/ws-ticket", as(WSTicketHandler(tickets, logger, store)))
	mux.Handle("/ws", WebSocketHandler(hub, messages, tickets, &config.Config{}, logger))
	RegisterConversationRoutes(mux, "/api/conversations", "/api/principals", store, as)
	if err := RegisterSendRoute(mux, "/api/messages", hub.MessageService(messages), 168*time.Hour, as, nil); err != nil {
		t.Fatal(err)
	}
	mux.Handle("GET /api/messages/sync", as(SyncHandler(messages, logger)))
	server := httptest.NewUnstartedServer(mux)
	// Short, so that a slow transfer shows whether it is exempt from them.
	server.Config.ReadTimeout, server.Config.WriteTimeout = time.Second, time.Second
	server.Start()
	t.Cleanup(server.Close)
	f := &socketFixture{t: t, db: db, url: server.URL, store: store, mux: mux, hub: hub, as: as, http: server}
	conversation, _, err := store.Create(ctx, "ann", nil, []repository.PrincipalRef{{Kind: "human", ID: "ben"}}, true)
	if err != nil {
		t.Fatal(err)
	}
	f.group = *conversation.ChannelID
	return f
}

func (f *socketFixture) call(user, method, path, body string) (int, []byte) {
	f.t.Helper()
	request, _ := http.NewRequest(method, f.url+path, strings.NewReader(body))
	request.Header.Set("X-Test-User", user)
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("Idempotency-Key", "k-"+time.Now().String())
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		f.t.Fatal(err)
	}
	defer response.Body.Close()
	data, _ := io.ReadAll(response.Body)
	return response.StatusCode, data
}

func (f *socketFixture) ticket(user, body string) string {
	f.t.Helper()
	status, data := f.call(user, "POST", "/api/ws-ticket", body)
	var out struct{ Ticket string }
	if status != 200 || json.Unmarshal(data, &out) != nil || out.Ticket == "" {
		f.t.Fatalf("ticket status=%d", status)
	}
	return out.Ticket
}

func (f *socketFixture) groupTicket(user string) string {
	return f.ticket(user, `{"channel_id":"`+f.group+`"}`)
}

func (f *socketFixture) dial(ticket, extra string) (*websocket.Conn, int) {
	f.t.Helper()
	conn, response, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(f.url, "http")+"/ws?ticket="+ticket+extra, nil)
	if err != nil {
		if response == nil {
			f.t.Fatal(err)
		}
		return nil, response.StatusCode
	}
	f.t.Cleanup(func() { conn.Close() })
	return conn, 101
}

// until reads frames until text arrives, returning every frame seen on the way.
func (f *socketFixture) until(conn *websocket.Conn, text string) []model.WSMessage {
	f.t.Helper()
	var seen []model.WSMessage
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		_, data, err := conn.ReadMessage()
		if err != nil {
			f.t.Fatalf("waiting for %q: %v", text, err)
		}
		found := false
		for _, line := range bytes.Split(data, []byte{'\n'}) {
			var m model.WSMessage
			if err := json.Unmarshal(line, &m); err != nil {
				f.t.Fatal(err)
			}
			seen = append(seen, m)
			found = found || m.TextContent == text
		}
		if found {
			return seen
		}
	}
}

// closed drains a socket that must end with a removal, and returns what it carried.
func (f *socketFixture) closed(conn *websocket.Conn) string {
	f.t.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var all []byte
	for {
		_, data, err := conn.ReadMessage()
		all = append(all, data...)
		if err != nil {
			var closeErr *websocket.CloseError
			if !errors.As(err, &closeErr) || closeErr.Code != chat.CloseRevoked {
				f.t.Fatalf("socket ended with %v, want close code %d", err, chat.CloseRevoked)
			}
			return string(all)
		}
	}
}

func TestConversationSocket(t *testing.T) {
	f := newSocketFixture(t)
	f.call("ann", "POST", "/api/messages", `{"text_content":"old secret","channel_id":"`+f.group+`"}`)
	f.call("ann", "POST", "/api/messages", `{"text_content":"old lounge"}`)

	if status, _ := f.call("eve", "POST", "/api/ws-ticket", `{"channel_id":"`+f.group+`"}`); status != 403 {
		t.Fatalf("outsider ticket status=%d", status)
	}
	// The URL cannot change what the ticket is bound to.
	lounge, _ := f.dial(f.ticket("eve", ""), "&channel_id="+f.group)
	ben, _ := f.dial(f.groupTicket("ben"), "")
	ann, _ := f.dial(f.groupTicket("ann"), "&channel_id=")

	if err := ann.WriteJSON(map[string]any{"text_content": "live secret", "channel_id": f.group}); err != nil {
		t.Fatal(err)
	}
	history := 0
	for _, m := range f.until(ben, "live secret") {
		if m.ChannelID == nil || *m.ChannelID != f.group {
			t.Fatalf("group socket got a frame for %v: %+v", m.ChannelID, m)
		}
		if m.Type == "history" {
			history++
		}
	}
	if history != 1 {
		t.Fatalf("group history=%d", history)
	}

	// A group socket never posts to the lounge, whatever the frame claims.
	for _, payload := range []string{`{"text_content":"escaped","channel_id":null}`, `{"text_content":"escaped"`} {
		if err := ann.WriteMessage(websocket.TextMessage, []byte(payload)); err != nil {
			t.Fatal(err)
		}
		f.until(ann, "Message not sent: it was not addressed to this conversation.")
	}
	var escaped int
	if err := f.db.QueryRow("SELECT count(*) FROM messages WHERE text_content LIKE '%escaped%'").Scan(&escaped); err != nil || escaped != 0 {
		t.Fatalf("stored=%d err=%v", escaped, err)
	}

	if err := lounge.WriteMessage(websocket.TextMessage, []byte("live lounge")); err != nil {
		t.Fatal(err)
	}
	for _, m := range f.until(lounge, "live lounge") {
		data, _ := json.Marshal(m)
		if m.ChannelID != nil || strings.Contains(string(data), "secret") || strings.Contains(string(data), `"ann"`) && m.Type == "presence" {
			t.Fatalf("lounge socket learned about the group: %s", data)
		}
	}
}

func TestMemberSocketRemoval(t *testing.T) {
	for name, remove := range map[string]func(*socketFixture) int{
		"removed by a member": func(f *socketFixture) int {
			status, _ := f.call("ann", "DELETE", "/api/conversations/"+f.group+"/members/human/ben", "")
			return status
		},
		"left": func(f *socketFixture) int {
			status, _ := f.call("ben", "POST", "/api/conversations/"+f.group+"/leave", "")
			return status
		},
	} {
		t.Run(name, func(t *testing.T) {
			f := newSocketFixture(t)
			phone, _ := f.dial(f.groupTicket("ben"), "")
			laptop, _ := f.dial(f.groupTicket("ben"), "")
			lounge, _ := f.dial(f.ticket("ben", ""), "")
			ann, _ := f.dial(f.groupTicket("ann"), "")
			outstanding := f.groupTicket("ben")
			if status := remove(f); status != 204 {
				t.Fatalf("removal status=%d", status)
			}
			// The answer came after the cut, so anything sent now must be unseen.
			if status, _ := f.call("ann", "POST", "/api/messages", `{"text_content":"after removal","channel_id":"`+f.group+`"}`); status != 201 {
				t.Fatalf("remaining member send=%d", status)
			}
			for _, conn := range []*websocket.Conn{phone, laptop} {
				if strings.Contains(f.closed(conn), "after removal") {
					t.Fatal("removed member received a later message")
				}
			}
			if _, status := f.dial(outstanding, ""); status != 401 {
				t.Fatalf("outstanding ticket status=%d", status)
			}
			f.until(ann, "after removal")
			if err := lounge.WriteMessage(websocket.TextMessage, []byte("still here")); err != nil {
				t.Fatal(err)
			}
			f.until(lounge, "still here")
		})
	}
}

func TestLastHumanLeavingClosesTheGroup(t *testing.T) {
	f := newSocketFixture(t)
	ann, _ := f.dial(f.groupTicket("ann"), "")
	ben, _ := f.dial(f.groupTicket("ben"), "")
	for _, user := range []string{"ben", "ann"} {
		if status, _ := f.call(user, "POST", "/api/conversations/"+f.group+"/leave", ""); status != 204 {
			t.Fatalf("%s leave=%d", user, status)
		}
	}
	f.closed(ann)
	f.closed(ben)
	if status, _ := f.call("ann", "POST", "/api/ws-ticket", `{"channel_id":"`+f.group+`"}`); status != 403 {
		t.Fatalf("empty group ticket=%d", status)
	}
}

// Removal races the whole connect sequence. Whichever wins, a message sent after
// the removal was acknowledged must never reach the removed member.
func TestRemovalRacesConnect(t *testing.T) {
	f := newSocketFixture(t)
	ctx := context.Background()
	ben := repository.PrincipalRef{Kind: "human", ID: "ben"}
	for i := range 40 {
		if err := f.store.ChangeMember(ctx, "ann", f.group, ben, true); err != nil {
			t.Fatal(err)
		}
		ticket := f.groupTicket("ben")
		var conn *websocket.Conn
		var wait sync.WaitGroup
		wait.Add(2)
		go func() { defer wait.Done(); conn, _ = f.dial(ticket, "") }()
		go func() {
			defer wait.Done()
			time.Sleep(time.Duration(i) * 100 * time.Microsecond)
			if err := f.store.ChangeMember(ctx, "ann", f.group, ben, false); err != nil {
				t.Error(err)
			}
		}()
		wait.Wait()
		if t.Failed() {
			return
		}
		f.call("ann", "POST", "/api/messages", `{"text_content":"canary","channel_id":"`+f.group+`"}`)
		if conn != nil {
			// Earlier rounds' canaries may legitimately appear as history.
			for _, line := range strings.Split(f.closed(conn), "\n") {
				if strings.Contains(line, "canary") && strings.Contains(line, `"type":"chat"`) {
					t.Fatalf("round %d: message after removal was delivered", i)
				}
			}
		}
	}
}
