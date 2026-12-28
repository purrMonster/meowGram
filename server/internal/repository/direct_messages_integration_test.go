package repository

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"meowgram/server/internal/testutil"
)

const otherBot = "77777777-7777-4777-8777-777777777777"

type directFixture struct {
	*testing.T
	db            *sql.DB
	conversations *ConversationRepository
	messages      *MessageRepository
	keys          int
}

func newDirectFixture(t *testing.T) *directFixture {
	db, c := managementDB(t)
	schemaExec(t, db, "INSERT INTO bot_principals(id,username) VALUES($1,'other-bot')", otherBot)
	return &directFixture{T: t, db: db, conversations: c, messages: NewMessageRepository(db)}
}

func (f *directFixture) try(bot, person, key, text string) (*SendResult, error) {
	return f.messages.CreateIdempotentDirect(context.Background(), SendPrincipal{Kind: "bot", ID: bot, Username: "bot"}, key, text, text, person, 168*time.Hour, func() error { return nil })
}

// send uses a new key each time and returns the chat the message went to.
func (f *directFixture) send(bot, person string) string {
	f.Helper()
	f.keys++
	result, err := f.try(bot, person, fmt.Sprintf("send-%d", f.keys), "reminder")
	if err != nil {
		f.Fatal(err)
	}
	if result.Message.ChannelID == nil {
		f.Fatal("a private message went to the lounge")
	}
	return *result.Message.ChannelID
}

func (f *directFixture) refused(bot, person string) {
	f.Helper()
	f.keys++
	before := f.counts()
	if _, err := f.try(bot, person, fmt.Sprintf("send-%d", f.keys), "reminder"); !errors.Is(err, ErrRecipientUnavailable) {
		f.Fatalf("got %v, want ErrRecipientUnavailable", err)
	}
	if after := f.counts(); after != before {
		f.Fatalf("a refused send changed the database: %s, was %s", after, before)
	}
}

func (f *directFixture) counts() (counts string) {
	f.Helper()
	if err := f.db.QueryRow(`SELECT (SELECT count(*) FROM conversations)||' chats, '||(SELECT count(*) FROM conversation_members)||' members, '||
  (SELECT count(*) FROM messages)||' messages, '||(SELECT count(*) FROM bot_direct_chats)||' direct'`).Scan(&counts); err != nil {
		f.Fatal(err)
	}
	return counts
}

func (f *directFixture) change(actor, chat string, target PrincipalRef, add bool) {
	f.Helper()
	if err := f.conversations.ChangeMember(context.Background(), actor, chat, target, add); err != nil {
		f.Fatal(err)
	}
}

func TestDirectSendOpensOnePrivateChatPerBotAndPerson(t *testing.T) {
	f := newDirectFixture(t)
	chat := f.send(schemaBot, "a")
	view, err := f.conversations.List(context.Background(), "a", 50, "")
	if err != nil || len(view.Conversations) != 2 {
		t.Fatalf("a's chats: %+v %v", view.Conversations, err)
	}
	got := view.Conversations[1]
	if *got.ChannelID != chat || got.Name != nil || got.MemberSummary.Count != 2 || got.UnreadCount != 1 {
		t.Fatalf("unexpected chat %+v", got)
	}
	if f.send(schemaBot, "a") != chat {
		t.Fatal("the second message opened another chat")
	}
	if f.send(schemaBot, "b") == chat || f.send(otherBot, "a") == chat {
		t.Fatal("two people or two bots share a private chat")
	}
	var kind, id string
	if err := f.db.QueryRow("SELECT created_by_kind,created_by_id FROM conversations WHERE id=$1", chat).Scan(&kind, &id); err != nil || kind != "bot" || id != schemaBot {
		t.Fatalf("creator %s %s %v", kind, id, err)
	}
	if view, err = f.conversations.List(context.Background(), "c", 50, ""); err != nil || len(view.Conversations) != 1 {
		t.Fatalf("someone else sees a private chat: %+v %v", view.Conversations, err)
	}
}

func TestDirectSendUsesTheChatThePersonStarted(t *testing.T) {
	f := newDirectFixture(t)
	started := managementCreate(t, f.conversations, "a", nil, PrincipalRef{"bot", schemaBot})
	if f.send(schemaBot, "a") != *started.ChannelID {
		t.Fatal("a second chat was opened beside the existing one")
	}
}

func TestDirectSendKeepsARenamedChat(t *testing.T) {
	f := newDirectFixture(t)
	chat, name := f.send(schemaBot, "a"), "Reminders"
	if _, err := f.conversations.Rename(context.Background(), "a", chat, &name); err != nil {
		t.Fatal(err)
	}
	if f.send(schemaBot, "a") != chat {
		t.Fatal("renaming the chat opened a second one")
	}
}

func TestDirectSendNeverReachesAThirdPerson(t *testing.T) {
	f := newDirectFixture(t)
	chat := f.send(schemaBot, "a")
	f.change("a", chat, PrincipalRef{"human", "b"}, true)
	private := f.send(schemaBot, "a")
	if private == chat {
		t.Fatal("b can read a's private message")
	}
	if f.send(schemaBot, "a") != private {
		t.Fatal("the new private chat was not kept")
	}
}

func TestDirectSendIsRefusedAfterThePersonLeavesUntilTheyStartAgain(t *testing.T) {
	f := newDirectFixture(t)
	for name, removed := range map[string]PrincipalRef{
		"leaves":          {"human", "a"},
		"removes the bot": {"bot", schemaBot},
	} {
		t.Run(name, func(t *testing.T) {
			chat := f.send(schemaBot, "a")
			f.change("a", chat, removed, false)
			f.refused(schemaBot, "a")
			f.refused(schemaBot, "a")
			f.send(otherBot, "a")
			f.send(schemaBot, "b")
			again := managementCreate(t, f.conversations, "a", nil, PrincipalRef{"bot", schemaBot})
			if f.send(schemaBot, "a") != *again.ChannelID {
				t.Fatal("the chat the person started again was not used")
			}
		})
	}
}

func TestDirectSendRefusesUnknownPeople(t *testing.T) {
	f := newDirectFixture(t)
	f.refused(schemaBot, "nobody")
	// A bot can't be reached this way, even by its id.
	f.refused(schemaBot, otherBot)
	if _, err := f.messages.CreateIdempotentDirect(context.Background(), SendPrincipal{Kind: "human", ID: "a"}, "k", "x", "x", "b", 168*time.Hour, func() error { return nil }); !errors.Is(err, ErrConversationInput) {
		t.Fatalf("a person used the bot's way in: %v", err)
	}
	for _, bad := range []string{"", "nul\x00", string(bytes.Repeat([]byte("x"), 256))} {
		if _, err := f.try(schemaBot, bad, "k", "x"); !errors.Is(err, ErrConversationInput) {
			t.Fatalf("recipient %q: %v", bad, err)
		}
	}
}

func TestDirectSendRefusedByTheBudgetOpensNoChat(t *testing.T) {
	f := newDirectFixture(t)
	before, refusal := f.counts(), errors.New("budget")
	_, err := f.messages.CreateIdempotentDirect(context.Background(), SendPrincipal{Kind: "bot", ID: schemaBot}, "k", "x", "x", "a", 168*time.Hour, func() error { return refusal })
	if !errors.Is(err, refusal) || f.counts() != before {
		t.Fatalf("%v; %s, was %s", err, f.counts(), before)
	}
}

func TestDirectSendReplay(t *testing.T) {
	f := newDirectFixture(t)
	first, err := f.try(schemaBot, "a", "key", "text")
	if err != nil {
		t.Fatal(err)
	}
	same, err := f.try(schemaBot, "a", "key", "text")
	if err != nil || !same.Replay || !bytes.Equal(first.Body, same.Body) {
		t.Fatalf("replay changed: %v", err)
	}
	for name, send := range map[string]func() (*SendResult, error){
		"other text":   func() (*SendResult, error) { return f.try(schemaBot, "a", "key", "changed") },
		"other person": func() (*SendResult, error) { return f.try(schemaBot, "b", "key", "text") },
		"by channel": func() (*SendResult, error) {
			return f.messages.CreateIdempotentChannel(context.Background(), SendPrincipal{Kind: "bot", ID: schemaBot}, "key", "text", "text", first.Message.ChannelID, 168*time.Hour, func() error { return nil })
		},
	} {
		if _, err := send(); !errors.Is(err, ErrIdempotencyConflict) {
			t.Errorf("%s: %v, want a conflict", name, err)
		}
	}
	f.change("a", *first.Message.ChannelID, PrincipalRef{"human", "b"}, true)
	if same, err = f.try(schemaBot, "a", "key", "text"); err != nil || !bytes.Equal(first.Body, same.Body) {
		t.Fatalf("replay after b joined: %v", err)
	}
	f.change("a", *first.Message.ChannelID, PrincipalRef{"human", "b"}, false)
	f.change("a", *first.Message.ChannelID, PrincipalRef{"human", "a"}, false)
	if _, err = f.try(schemaBot, "a", "key", "text"); !errors.Is(err, ErrRecipientUnavailable) {
		t.Fatalf("replay after a left: %v", err)
	}
}

// First messages racing each other, a person starting the same chat, and one
// repeated key must still end in one chat per person.
func TestDirectSendConcurrentFirstMessages(t *testing.T) {
	f := newDirectFixture(t)
	people := []string{"a", "b", "c"}
	const each = 12
	var wg sync.WaitGroup
	start, failures := make(chan struct{}), make(chan error, 200)
	run := func(send func() error) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			if err := send(); err != nil {
				failures <- err
			}
		}()
	}
	for _, person := range people {
		for i := range each {
			run(func() error { _, err := f.try(schemaBot, person, fmt.Sprintf("%s-%d", person, i), "x"); return err })
			run(func() error { _, err := f.try(schemaBot, person, person+"-same", "x"); return err })
		}
		run(func() error {
			_, _, err := f.conversations.Create(context.Background(), person, nil, []PrincipalRef{{"bot", schemaBot}}, true)
			return err
		})
	}
	close(start)
	wg.Wait()
	close(failures)
	for err := range failures {
		t.Error(err)
	}
	if got, want := f.counts(), "3 chats, 6 members, 39 messages, 3 direct"; got != want {
		t.Fatalf("got %s, want %s", got, want)
	}
}

func TestDirectChatMigrationKeepsWhoLeft(t *testing.T) {
	db, m, _ := testutil.Database(t)
	if err := m.Up(); err != nil {
		t.Fatal(err)
	}
	schemaExec(t, db, "INSERT INTO users(authelia_sub,username) VALUES('a','a')")
	schemaExec(t, db, "INSERT INTO bot_principals(id,username) VALUES($1,'bot')", otherBot)
	f := &directFixture{T: t, db: db, conversations: NewConversationRepository(db), messages: NewMessageRepository(db)}
	f.change("a", f.send(otherBot, "a"), PrincipalRef{"human", "a"}, false)
	if err := m.Steps(-1); err != nil {
		t.Fatal(err)
	}
	if err := m.Up(); err != nil {
		t.Fatal(err)
	}
	f.refused(otherBot, "a")
	// Deleting the person still works and takes the record along.
	schemaExec(t, db, "DELETE FROM users WHERE authelia_sub='a'")
}
