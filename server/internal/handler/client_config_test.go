package handler

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	"meowgram/server/internal/config"
)

func TestClientConfigExposesOnlyPublicSignInSettings(t *testing.T) {
	cfg := &config.Config{
		AutheliaIssuer:        "https://authelia.example.home.arpa",
		AutheliaClientID:      "meowgram",
		WSEndpoint:            "/ws",
		WSTicketEndpoint:      "/api/ws-ticket",
		SyncEndpoint:          "/api/messages/sync",
		PushDeviceEndpoint:    "/api/push/devices",
		HealthEndpoint:        "/healthz",
		ConversationsEndpoint: "/custom/chats",
		PrincipalsEndpoint:    "/api/principals",
		DatabaseURL:           "postgres://meowgram:secret@db/meowgram",
		GoogleCredentials:     "/run/secrets/fcm.json",
	}
	res := httptest.NewRecorder()
	ClientConfigHandler(cfg).ServeHTTP(res, httptest.NewRequest("GET", ClientConfigPath, nil))

	if res.Code != 200 {
		t.Fatalf("status %d", res.Code)
	}
	if ct := res.Header().Get("Content-Type"); ct != "application/json; charset=utf-8" {
		t.Fatalf("content type %q", ct)
	}
	var got map[string]string
	if err := json.Unmarshal(res.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"issuer":             "https://authelia.example.home.arpa",
		"client_id":          "meowgram",
		"ws_path":            "/ws",
		"ws_ticket_path":     "/api/ws-ticket",
		"sync_path":          "/api/messages/sync",
		"push_devices_path":  "/api/push/devices",
		"health_path":        "/healthz",
		"conversations_path": "/custom/chats",
		"principals_path":    "/api/principals",
	}
	if len(got) != len(want) {
		t.Fatalf("unexpected fields: %v", got)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
}

func TestClientConfigOffersMediaOnlyWhenOn(t *testing.T) {
	cfg := &config.Config{Media: config.Media{APIURL: "https://immich.example.home.arpa/api", KeyFile: "/run/secrets/immich", ImageMaxBytes: 5, VideoMaxBytes: 9}}
	for on, want := range map[bool]string{false: "", true: `{"path":"/api/media","image_max_bytes":5,"video_max_bytes":9,"share_key_path":"/api/share-key"}`} {
		cfg.Media.Enabled = on
		res := httptest.NewRecorder()
		ClientConfigHandler(cfg).ServeHTTP(res, httptest.NewRequest("GET", ClientConfigPath, nil))
		var got map[string]json.RawMessage
		if err := json.Unmarshal(res.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if string(got["media"]) != want {
			t.Errorf("on=%v: %s", on, got["media"])
		}
	}
}

func TestClientConfigOffersWebPushOnlyWhenOn(t *testing.T) {
	cfg := &config.Config{WebPush: config.WebPush{KeyFile: "/run/secrets/vapid.pem", PublicKey: "BPublicKey"}}
	for on, want := range map[bool]string{false: "", true: `{"path":"/api/push/web","key":"BPublicKey"}`} {
		cfg.WebPush.Enabled = on
		res := httptest.NewRecorder()
		ClientConfigHandler(cfg).ServeHTTP(res, httptest.NewRequest("GET", ClientConfigPath, nil))
		var got map[string]json.RawMessage
		if err := json.Unmarshal(res.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if string(got["web_push"]) != want {
			t.Errorf("on=%v: %s", on, got["web_push"])
		}
		if strings.Contains(res.Body.String(), "vapid.pem") {
			t.Fatal("the key file's path is public")
		}
	}
}
