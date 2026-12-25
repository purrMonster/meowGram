package repository

import (
	"context"
	"database/sql"
	"slices"
	"testing"
	"time"
)

func TestAlertTargetsFollowMembershipMuteCapabilityAndLease(t *testing.T) {
	db, conversations := managementDB(t)
	ctx := context.Background()
	devices := NewDeviceRepository(db)
	group := managementCreate(t, conversations, "a", nil, PrincipalRef{"human", "b"}, PrincipalRef{"human", "c"}, PrincipalRef{"bot", schemaBot}).ChannelID
	register := func(sub, token string, groups bool, lease time.Duration) {
		t.Helper()
		if err := devices.Register(ctx, sub, token, groups, time.Now().Add(lease)); err != nil {
			t.Fatal(err)
		}
	}
	register("a", "a-new", true, time.Hour)
	register("b", "b-new", true, time.Hour)
	register("b", "b-old", false, time.Hour)
	register("c", "c-expired", true, -time.Hour)
	register("outsider", "outsider-new", true, time.Hour)
	expect := func(what string, channel *string, exclude string, want ...string) {
		t.Helper()
		rows, err := devices.AlertTargets(ctx, channel, exclude, 0)
		if err != nil {
			t.Fatal(err)
		}
		got := []string{}
		for _, d := range rows {
			got = append(got, d.Token)
		}
		slices.Sort(got)
		if !slices.Equal(got, want) {
			t.Fatalf("%s: got %v want %v", what, got, want)
		}
	}
	may := func(channel *string, exclude, sub string, want bool) {
		t.Helper()
		if got, err := devices.MayAlert(ctx, channel, exclude, sub); err != nil || got != want {
			t.Fatalf("MayAlert(%v,%q,%q)=%v err=%v want %v", channel, exclude, sub, got, err, want)
		}
	}
	expect("lounge reaches every device", nil, "", "a-new", "b-new", "b-old", "outsider-new")
	expect("lounge without its sender", nil, "b", "a-new", "outsider-new")
	expect("group: members on group-aware devices", group, "", "a-new", "b-new")
	expect("group without its sender", group, "a", "b-new")
	may(group, "", "a", false) // nothing to read yet
	may(nil, "", "outsider", false)
	inGroup, inLounge := storeMessage(t, db, "c", group), storeMessage(t, db, "c", nil)
	people := func(channel *string, exclude string, want ...string) {
		t.Helper()
		if got, err := devices.AlertPeople(ctx, channel, exclude); err != nil || !slices.Equal(got, want) {
			t.Fatalf("AlertPeople(%v,%q)=%v err=%v want %v", channel, exclude, got, err, want)
		}
	}
	people(group, "c", "a", "b")
	people(group, "a", "b")
	people(nil, "c", "a", "b", "outsider")
	may(group, "", "c", false) // only their own message
	may(group, "", "a", true)
	may(group, "a", "a", false)
	may(group, "", "outsider", false)
	may(nil, "", "outsider", true)
	may(nil, "", "unknown", false)

	for _, read := range []struct {
		channel *string
		id      string
	}{{group, inGroup}, {nil, inLounge}} {
		if err := conversations.MarkRead(ctx, "a", read.channel, read.id); err != nil {
			t.Fatal(err)
		}
	}
	people(group, "c", "b")
	people(nil, "c", "b", "outsider")
	storeMessage(t, db, "b", group)
	people(group, "b", "a", "c")
	people(nil, "", "b", "outsider") // reading one chat says nothing about another

	if err := conversations.SetMute(ctx, "b", group, true); err != nil {
		t.Fatal(err)
	}
	expect("muted group", group, "", "a-new")
	expect("mute is per conversation", nil, "", "a-new", "b-new", "b-old", "outsider-new")
	may(group, "", "b", false)
	if err := conversations.SetMute(ctx, "outsider", nil, true); err != nil {
		t.Fatal(err)
	}
	expect("muted lounge", nil, "", "a-new", "b-new", "b-old")

	register("a", "a-new", false, time.Hour) // went back to an older app
	expect("downgraded app is lounge-only", group, "")
	register("outsider", "a-new", true, time.Hour) // phone now signed in as someone else
	expect("reassigned device follows its new owner", group, "")
	register("c", "c-new", true, time.Hour)
	expect("current member", group, "", "c-new")
	if err := conversations.ChangeMember(ctx, "a", *group, PrincipalRef{"human", "c"}, false); err != nil {
		t.Fatal(err)
	}
	expect("removed member", group, "")
	may(group, "", "c", false)
}

func TestAlertTargetsPageBeyondOneBatch(t *testing.T) {
	db, conversations := managementDB(t)
	ctx := context.Background()
	devices := NewDeviceRepository(db)
	group := managementCreate(t, conversations, "a", nil, PrincipalRef{"human", "b"}).ChannelID
	schemaExec(t, db, `INSERT INTO push_devices(user_sub,token,expires_at,supports_conversations)
 SELECT CASE WHEN i%2=0 THEN 'b' ELSE 'outsider' END,'t'||i,now()+interval '1 hour',true FROM generate_series(1,2002) i`)
	total, after := 0, int64(0)
	for _, want := range []int{500, 500, 1} {
		rows, err := devices.AlertTargets(ctx, group, "a", after)
		if err != nil || len(rows) != want {
			t.Fatalf("page=%d want=%d err=%v", len(rows), want, err)
		}
		total += len(rows)
		after = rows[len(rows)-1].ID
	}
	if total != 1001 {
		t.Fatalf("total=%d", total)
	}
}

func storeMessage(t *testing.T, db *sql.DB, sender string, channel *string) (id string) {
	t.Helper()
	if err := db.QueryRow(`INSERT INTO messages(sender_id,channel_id,text_content,created_at) VALUES($1,$2,'x',clock_timestamp()) RETURNING id`, sender, channel).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}
