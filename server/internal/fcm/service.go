package fcm

import (
	"context"
	"errors"
	"log/slog"
	"time"

	firebase "firebase.google.com/go/v4"
	"firebase.google.com/go/v4/messaging"
	"google.golang.org/api/option"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/repository"
)

type DeviceStore interface {
	AlertTargets(ctx context.Context, channel *string, excludeSub string, after int64) ([]repository.PushDevice, error)
	DeleteInvalid(context.Context, string) error
}
type Sender interface {
	SendEachForMulticast(context.Context, *messaging.MulticastMessage) (*messaging.BatchResponse, error)
}
type Service struct {
	client     Sender
	devices    DeviceStore
	retryDelay time.Duration
}

func NewService(ctx context.Context, logger *slog.Logger, credentialsFile string, devices DeviceStore) (*Service, error) {
	app, err := firebase.NewApp(ctx, nil, option.WithCredentialsFile(credentialsFile))
	if err != nil {
		return nil, errors.New("unable to initialize push service")
	}
	client, err := app.Messaging(ctx)
	if err != nil {
		return nil, errors.New("unable to initialize push sender")
	}
	return &Service{client: client, devices: devices, retryDelay: 500 * time.Millisecond}, nil
}

// The collapse tag and data are the same for every conversation, so neither the
// provider nor a lock screen learns which group was active.
const activityTag = "meowgram_activity"

const attempts = 3

var errRequest = errors.New("push provider request failed")

// PublishActivity alerts current, unmuted readers on unexpired devices. No public
// topic is used. Recipients are read again for every page and every retry; one bad
// token or page does not keep the remaining devices from being alerted.
func (s *Service) PublishActivity(ctx context.Context, activity chat.PushActivity) error {
	var cursor int64
	var failure error
	for {
		var devices []repository.PushDevice
		var batch *messaging.BatchResponse
		for attempt := 0; ; attempt++ {
			var err error
			devices, err = s.devices.AlertTargets(ctx, activity.ChannelID, activity.ExcludeHuman, cursor)
			if err != nil {
				return errors.New("unable to load push recipients")
			}
			if len(devices) == 0 {
				return failure
			}
			batch, err = s.client.SendEachForMulticast(ctx, message(devices))
			if err == nil {
				break
			}
			// Provider errors can contain device tokens. Never return them.
			if attempt == attempts-1 {
				return errRequest
			}
			select {
			case <-time.After(s.retryDelay << attempt):
			case <-ctx.Done():
				return errRequest
			}
		}
		for i, response := range batch.Responses {
			if response.Success || i >= len(devices) {
				continue
			}
			if !messaging.IsUnregistered(response.Error) {
				failure = errors.New("push provider rejected one or more deliveries")
			} else if err := s.devices.DeleteInvalid(ctx, devices[i].Token); err != nil {
				failure = errors.New("unable to remove expired push token")
			}
		}
		cursor = devices[len(devices)-1].ID
		if len(devices) < 500 {
			return failure
		}
	}
}

func message(devices []repository.PushDevice) *messaging.MulticastMessage {
	tokens := make([]string, len(devices))
	for i, d := range devices {
		tokens[i] = d.Token
	}
	return &messaging.MulticastMessage{
		Tokens:       tokens,
		Notification: &messaging.Notification{Title: chat.PushTitle, Body: chat.PushBody},
		Data:         map[string]string{"type": activityTag},
		Android:      &messaging.AndroidConfig{CollapseKey: activityTag, Notification: &messaging.AndroidNotification{Tag: activityTag}},
		APNS:         &messaging.APNSConfig{Headers: map[string]string{"apns-collapse-id": activityTag}, Payload: &messaging.APNSPayload{Aps: &messaging.Aps{Sound: "default", ThreadID: activityTag}}},
	}
}
