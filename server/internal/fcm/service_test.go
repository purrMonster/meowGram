package fcm

import (
	"context"
	"errors"
	"firebase.google.com/go/v4/messaging"
	"fmt"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/repository"
	"strings"
	"testing"
)

type fakeDevices struct{ count int }

func (d fakeDevices) AlertTargets(_ context.Context, _ *string, _ string, after int64) ([]repository.PushDevice, error) {
	devices := []repository.PushDevice{}
	for id := after + 1; id <= int64(d.count) && len(devices) < 500; id++ {
		devices = append(devices, repository.PushDevice{ID: id, Token: fmt.Sprintf("scratch-%d", id)})
	}
	return devices, nil
}
func (d fakeDevices) DeleteInvalid(context.Context, string) error { return nil }

type fakeSender struct {
	calls int
	total int
	fail  bool
}

func (f *fakeSender) SendEachForMulticast(_ context.Context, msg *messaging.MulticastMessage) (*messaging.BatchResponse, error) {
	f.calls++
	f.total += len(msg.Tokens)
	if f.fail {
		return nil, errors.New("provider error contains sensitive token")
	}
	result := &messaging.BatchResponse{}
	for range msg.Tokens {
		result.Responses = append(result.Responses, &messaging.SendResponse{Success: true})
	}
	return result, nil
}
func TestPushUsesOnlyRegisteredDevicesInBatches(t *testing.T) {
	for _, count := range []int{0, 1, 1001} {
		sender := &fakeSender{}
		service := Service{client: sender, devices: fakeDevices{count}}
		if err := service.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
			t.Fatal(err)
		}
		if sender.total != count || sender.calls != (count+499)/500 {
			t.Fatalf("incorrect recipient count: %+v", sender)
		}
	}
}
func TestPushErrorsDoNotExposeTokens(t *testing.T) {
	service := Service{client: &fakeSender{fail: true}, devices: fakeDevices{1}}
	err := service.PublishActivity(context.Background(), chat.PushActivity{})
	if err == nil || err.Error() != "push provider request failed" {
		t.Fatal("unsafe provider error")
	}
}

type recordingDevices struct {
	lookups int
	channel *string
	exclude string
	revoked bool
}

func (d *recordingDevices) AlertTargets(_ context.Context, channel *string, exclude string, _ int64) ([]repository.PushDevice, error) {
	d.lookups++
	d.channel, d.exclude = channel, exclude
	if d.revoked {
		return nil, nil
	}
	return []repository.PushDevice{{ID: 1, Token: "scratch"}}, nil
}
func (d *recordingDevices) DeleteInvalid(context.Context, string) error { return nil }

type senderFunc func(*messaging.MulticastMessage) (*messaging.BatchResponse, error)

func (f senderFunc) SendEachForMulticast(_ context.Context, m *messaging.MulticastMessage) (*messaging.BatchResponse, error) {
	return f(m)
}

func TestPushRetryReadsRecipientsAgain(t *testing.T) {
	devices := &recordingDevices{}
	calls := 0
	service := Service{devices: devices, client: senderFunc(func(*messaging.MulticastMessage) (*messaging.BatchResponse, error) {
		calls++
		devices.revoked = true // removed or muted while the first attempt failed
		return nil, errors.New("unavailable")
	})}
	if err := service.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
		t.Fatal(err)
	}
	if calls != 1 || devices.lookups != 2 {
		t.Fatalf("calls=%d lookups=%d", calls, devices.lookups)
	}
}

func TestPushPayloadNeverNamesTheConversation(t *testing.T) {
	group := "10000000-0000-0000-0000-000000000001"
	payload := func(activity chat.PushActivity) string {
		devices, sent := &recordingDevices{}, ""
		service := Service{devices: devices, client: senderFunc(func(m *messaging.MulticastMessage) (*messaging.BatchResponse, error) {
			sent = fmt.Sprintf("%+v %+v %+v %+v %+v", *m.Notification, m.Data, *m.Android.Notification, m.Android.CollapseKey, m.APNS.Headers)
			return &messaging.BatchResponse{Responses: []*messaging.SendResponse{{Success: true}}}, nil
		})}
		if err := service.PublishActivity(context.Background(), activity); err != nil {
			t.Fatal(err)
		}
		if devices.channel != activity.ChannelID || devices.exclude != activity.ExcludeHuman {
			t.Fatal("recipient filter lost")
		}
		return sent
	}
	lounge, private := payload(chat.PushActivity{}), payload(chat.PushActivity{ChannelID: &group, ExcludeHuman: "secret-cat"})
	if lounge != private || strings.Contains(private, group) || strings.Contains(private, "secret-cat") {
		t.Fatalf("payload reveals the conversation: %s", private)
	}
}

func TestPushOneRejectedTokenDoesNotStopLaterPages(t *testing.T) {
	seen := 0
	service := Service{devices: fakeDevices{1001}, client: senderFunc(func(m *messaging.MulticastMessage) (*messaging.BatchResponse, error) {
		b := &messaging.BatchResponse{}
		for range m.Tokens {
			seen++
			b.Responses = append(b.Responses, &messaging.SendResponse{Success: seen != 3, Error: errors.New("rejected")})
		}
		return b, nil
	})}
	if err := service.PublishActivity(context.Background(), chat.PushActivity{}); err == nil || seen != 1001 {
		t.Fatalf("seen=%d err=%v", seen, err)
	}
}
