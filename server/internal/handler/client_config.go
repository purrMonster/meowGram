package handler

import (
	"encoding/json"
	"net/http"

	"meowgram/server/internal/config"
)

// ClientConfigPath is fixed: a client fetches it before it knows anything else
// about the server, so it can't be an environment-configured path.
const ClientConfigPath = "/api/client-config"

// ClientConfigResponse is what a generic (domain-free) client build needs to
// sign in and connect. Everything here is public: the issuer and the public
// OAuth client ID are visible in any login redirect anyway.
type ClientConfigResponse struct {
	Issuer          string `json:"issuer"`
	ClientID        string `json:"client_id"`
	WSPath          string `json:"ws_path"`
	WSTicketPath    string `json:"ws_ticket_path"`
	SyncPath        string `json:"sync_path"`
	PushDevicesPath string `json:"push_devices_path"`
	HealthPath      string `json:"health_path"`
	// Absent before 2.1; clients then assume the default paths.
	ConversationsPath string `json:"conversations_path"`
	PrincipalsPath    string `json:"principals_path"`
	// Absent when photos and videos are off, and before 3.0.
	Media *ClientMediaConfig `json:"media,omitempty"`
	// Absent when alerts through ntfy are off, and before 3.0.
	AlertsPath string `json:"alerts_path,omitempty"`
	// Absent when Web Push is off, and before 3.1.
	WebPush *ClientWebPushConfig `json:"web_push,omitempty"`
}

// ClientWebPushConfig is what a browser needs to subscribe: where to register,
// and the server's public VAPID key (its applicationServerKey).
type ClientWebPushConfig struct {
	Path string `json:"path"`
	Key  string `json:"key"`
}

// ClientMediaConfig lets the app refuse a file before sending it.
type ClientMediaConfig struct {
	Path          string `json:"path"`
	ImageMaxBytes int64  `json:"image_max_bytes"`
	VideoMaxBytes int64  `json:"video_max_bytes"`
	// Where the app makes the key for the iPhone Shortcut. Absent on older servers.
	ShareKeyPath string `json:"share_key_path"`
}

// ClientConfigHandler serves the server's sign-in and endpoint settings, so the
// published app and web image carry no domain of their own.
func ClientConfigHandler(cfg *config.Config) http.HandlerFunc {
	var media *ClientMediaConfig
	if cfg.Media.Enabled {
		media = &ClientMediaConfig{Path: MediaPath, ImageMaxBytes: cfg.Media.ImageMaxBytes, VideoMaxBytes: cfg.Media.VideoMaxBytes, ShareKeyPath: ShareKeyPath}
	}
	var alerts string
	if cfg.Ntfy.Enabled {
		alerts = AlertsPath
	}
	var webPush *ClientWebPushConfig
	if cfg.WebPush.Enabled && cfg.WebPush.PublicKey != "" {
		webPush = &ClientWebPushConfig{Path: WebPushPath, Key: cfg.WebPush.PublicKey}
	}
	body, _ := json.Marshal(ClientConfigResponse{
		Issuer:          cfg.AutheliaIssuer,
		ClientID:        cfg.AutheliaClientID,
		WSPath:          cfg.WSEndpoint,
		WSTicketPath:    cfg.WSTicketEndpoint,
		SyncPath:        cfg.SyncEndpoint,
		PushDevicesPath: cfg.PushDeviceEndpoint,
		HealthPath:      cfg.HealthEndpoint,

		ConversationsPath: cfg.ConversationsEndpoint,
		PrincipalsPath:    cfg.PrincipalsEndpoint,
		Media:             media,
		AlertsPath:        alerts,
		WebPush:           webPush,
	})
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		// Clients cache it themselves; revalidate so issuer changes reach them.
		w.Header().Set("Cache-Control", "no-cache")
		_, _ = w.Write(body)
	}
}
