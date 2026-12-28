package repository

import (
	"context"
	"fmt"

	"meowgram/server/internal/testutil"
	"testing"
)

func TestWebPushSubscriptionsBelongToTheirLatestOwnerAndAreBounded(t *testing.T) {
	db, _ := managementDB(t)
	ctx := context.Background()
	repo := NewWebPushRepository(db)
	device := func(n int) WebPushSubscription {
		return WebPushSubscription{Endpoint: fmt.Sprintf("https://web.push.apple.com/%d", n), P256dh: "p", Auth: "a"}
	}
	if err := repo.Save(ctx, "a", device(1)); err != nil {
		t.Fatal(err)
	}
	// The same device signed in as someone else now alerts them only.
	if err := repo.Save(ctx, "b", device(1)); err != nil {
		t.Fatal(err)
	}
	if got, _ := repo.ForPerson(ctx, "a"); len(got) != 0 {
		t.Fatalf("a still has %v", got)
	}
	// Only the owner removes a device; Forget removes it for whoever has it.
	_ = repo.Delete(ctx, "a", device(1).Endpoint)
	if got, _ := repo.ForPerson(ctx, "b"); len(got) != 1 {
		t.Fatal("someone else removed b's device")
	}
	_ = repo.Forget(ctx, device(1).Endpoint)
	if got, _ := repo.ForPerson(ctx, "b"); len(got) != 0 {
		t.Fatal("a gone device was kept")
	}
	for n := range MaxWebPushDevices + 3 {
		if err := repo.Save(ctx, "c", device(100+n)); err != nil {
			t.Fatal(err)
		}
	}
	got, err := repo.ForPerson(ctx, "c")
	if err != nil || len(got) != MaxWebPushDevices {
		t.Fatalf("kept %d: %v", len(got), err)
	}
	for _, d := range got {
		if d.Endpoint == device(100).Endpoint {
			t.Fatal("the oldest device was kept over a newer one")
		}
	}
}

func TestWebPushMigrationGoesDownCleanly(t *testing.T) {
	db, m, _ := testutil.DatabaseThrough(t, 11)
	if err := m.Up(); err != nil {
		t.Fatal(err)
	}
	if err := m.Steps(-1); err != nil {
		t.Fatal(err)
	}
	var exists bool
	if err := db.QueryRow(`SELECT to_regclass('web_push_subscriptions') IS NOT NULL`).Scan(&exists); err != nil || exists {
		t.Fatalf("table still there: %v %v", exists, err)
	}
	if err := m.Up(); err != nil {
		t.Fatal(err)
	}
}
