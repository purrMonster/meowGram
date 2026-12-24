package chat

import (
	"context"
	"meowgram/server/internal/model"
	"testing"
	"time"
)

func TestLoungeSocketExcludesGroupWithLoungePositiveControl(t *testing.T) {
	pub := &fakePublisher{}
	hub := NewHub(quietLogger(), pub)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go hub.Run(ctx)
	client := newTestClient(hub, "viewer", 32)
	if !hub.RegisterClient(client) {
		t.Fatal("register")
	}
	channel := "10000000-0000-0000-0000-000000000001"
	hub.Publish(&model.WSMessage{Type: "chat", ID: "private", ChannelID: &channel})
	// Same broadcast queue is FIFO: observing this control proves the private
	// frame was processed, without relying on a sleep to infer non-delivery.
	hub.Publish(&model.WSMessage{Type: "chat", ID: "lounge"})
	timeout := time.NewTimer(2 * time.Second)
	defer timeout.Stop()
	for {
		select {
		case m := <-client.send:
			if m.ID == "private" {
				t.Fatal("private group leaked into legacy socket")
			}
			if m.ID == "lounge" {
				goto delivered
			}
		case <-timeout.C:
			t.Fatal("lounge positive control missing")
		}
	}
delivered:
	deadline := time.Now().Add(2 * time.Second)
	for pub.count() < 2 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if pub.count() != 2 { // each conversation alerts its own readers
		t.Fatalf("push signals=%d want one per conversation", pub.count())
	}
	cancel()
	<-hub.Done()
}

func scopedClient(h *Hub, sub string, channel *string) *Client {
	c := newTestClient(h, sub, 64)
	c.channel, c.quit = channel, make(chan struct{})
	return c
}

// frames drains what the Hub has queued so far. The Hub answers Revoke only after
// every earlier event, so it doubles as a barrier; the name matches no client.
func frames(h *Hub, c *Client) []*model.WSMessage {
	h.Revoke("barrier", "nobody")
	var out []*model.WSMessage
	for {
		select {
		case m, ok := <-c.send:
			if !ok {
				return out
			}
			out = append(out, m)
		default:
			return out
		}
	}
}

func TestConversationSocketsReceiveOnlyTheirOwnFrames(t *testing.T) {
	hub := NewHub(quietLogger(), nil)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go hub.Run(ctx)
	a, b := "10000000-0000-0000-0000-00000000000a", "10000000-0000-0000-0000-00000000000b"
	clients := map[string]*Client{"": scopedClient(hub, "lounge-cat", nil), a: scopedClient(hub, "a-cat", &a), b: scopedClient(hub, "b-cat", &b)}
	for _, scope := range []string{"", a, b} {
		hub.RegisterClient(clients[scope])
	}
	for _, channel := range []*string{nil, &a, &b} {
		// Unbuffered handoff keeps this ordered before the barrier below.
		done := make(chan struct{})
		go func() {
			hub.Publish(&model.WSMessage{Type: "chat", ID: "m-" + scopeKey(channel), ChannelID: channel})
			close(done)
		}()
		<-done
	}
	for deadline := time.Now().Add(2 * time.Second); len(hub.Broadcast) > 0 && time.Now().Before(deadline); {
		time.Sleep(time.Millisecond)
	}
	for scope, client := range clients {
		kinds := map[string]int{}
		for _, m := range frames(hub, client) {
			kinds[m.Type]++
			if scopeKey(m.ChannelID) != scope {
				t.Fatalf("%s frame for %q reached %q", m.Type, scopeKey(m.ChannelID), scope)
			}
			for _, u := range m.Users {
				if u.Sub != client.user.AutheliaSub {
					t.Fatalf("%q sees %q as present", scope, u.Sub)
				}
			}
		}
		if kinds["chat"] != 1 || kinds["system"] != 1 || kinds["presence"] != 1 {
			t.Fatalf("scope %q frames=%v", scope, kinds)
		}
	}
}

func TestRevokeClosesOnlyThatMembersGroupSockets(t *testing.T) {
	hub := NewHub(quietLogger(), nil)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go hub.Run(ctx)
	a := "10000000-0000-0000-0000-00000000000a"
	phone, laptop := scopedClient(hub, "cat", &a), scopedClient(hub, "cat", &a)
	lounge, peer := scopedClient(hub, "cat", nil), scopedClient(hub, "peer", &a)
	for _, c := range []*Client{phone, laptop, lounge, peer} {
		hub.RegisterClient(c)
	}
	hub.Revoke(a, "cat")
	for _, c := range []*Client{phone, laptop} {
		if !c.revoked() {
			t.Fatal("removed member kept a socket")
		}
	}
	if lounge.revoked() || peer.revoked() {
		t.Fatal("unrelated socket closed")
	}
	frames(hub, lounge)
	frames(hub, peer)
	hub.Publish(&model.WSMessage{Type: "chat", ID: "after", ChannelID: &a})
	for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(time.Millisecond) {
		if got := frames(hub, peer); len(got) == 1 && got[0].ID == "after" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("remaining member lost delivery")
		}
	}
	if len(frames(hub, lounge)) != 0 {
		t.Fatal("group message reached the lounge")
	}
	cancel()
	<-hub.Done()
	hub.Revoke(a, "peer") // must return after shutdown
}

func TestParseInboundNeverChangesConversation(t *testing.T) {
	a, b := "10000000-0000-0000-0000-00000000000a", "10000000-0000-0000-0000-00000000000b"
	for _, tc := range []struct {
		name, payload string
		bound         *string
		want          string
		ok            bool
	}{
		{"old app, text only", `{"text_content":"hi"}`, nil, "hi", true},
		{"old app, bare text", "hi", nil, "hi", true},
		{"old app, text like JSON", `{"mood": 1}`, nil, `{"mood": 1}`, true},
		{"old app, broken JSON text", "{oops", nil, "{oops", true},
		{"lounge named", `{"text_content":"hi","channel_id":null}`, nil, "hi", true},
		{"group named", `{"text_content":"hi","channel_id":"` + a + `"}`, &a, "hi", true},
		{"group implied", `{"text_content":"hi"}`, &a, "hi", true},
		{"upper-case id", `{"text_content":"hi","channel_id":"10000000-0000-0000-0000-00000000000A"}`, &a, "hi", true},
		{"other group", `{"text_content":"hi","channel_id":"` + b + `"}`, &a, "", false},
		{"lounge from group", `{"text_content":"hi","channel_id":null}`, &a, "", false},
		{"group from lounge", `{"text_content":"hi","channel_id":"` + a + `"}`, nil, "", false},
		{"broken, mentions a group", `{"text_content":"secret","channel_id":"` + a, nil, "", false},
		{"wrong type", `{"text_content":"hi","channel_id":7}`, nil, "", false},
		{"not a UUID", `{"text_content":"hi","channel_id":""}`, nil, "", false},
		{"named without text", `{"channel_id":null}`, nil, "", false},
		{"broken on a group", "{oops", &a, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := parseInbound([]byte(tc.payload), tc.bound)
			if got != tc.want || (err == nil) != tc.ok {
				t.Fatalf("got %q err=%v", got, err)
			}
		})
	}
}
