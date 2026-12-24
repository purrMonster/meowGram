package handler

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/ratelimit"
)

// AlertsPath tells a signed-in person how to receive alerts in the ntfy app.
const AlertsPath = "/api/alerts"

// Alerts is the part of the ntfy service that people see.
type Alerts interface {
	Server() string
	Topic(sub string) string
	SendTest(ctx context.Context, sub string) error
}

// RegisterAlertRoutes adds GET (the caller's own server and topic) and POST
// /test (one alert to the caller). human must authenticate a person.
func RegisterAlertRoutes(mux *http.ServeMux, alerts Alerts, logger *slog.Logger, human func(http.Handler) http.Handler) {
	serve := func(pattern string, handle func(w http.ResponseWriter, r *http.Request, sub string)) {
		mux.Handle(pattern, NoStore(human(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			user, ok := auth.UserFromContext(r.Context())
			if !ok || user == nil {
				writeSyncJSONError(w, http.StatusUnauthorized, "unauthorized", "bearer authentication required")
				return
			}
			handle(w, r, user.AutheliaSub)
		}))))
	}
	serve("GET "+AlertsPath, func(w http.ResponseWriter, _ *http.Request, sub string) {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		_ = json.NewEncoder(w).Encode(struct {
			Server string `json:"server"`
			Topic  string `json:"topic"`
		}{alerts.Server(), alerts.Topic(sub)})
	})
	// ntfy.sh counts alerts per day for the whole household.
	tests := ratelimit.New(6, 3)
	serve("POST "+AlertsPath+"/test", func(w http.ResponseWriter, r *http.Request, sub string) {
		if allowed, _ := tests.Allow(sub); !allowed {
			writeSyncJSONError(w, http.StatusTooManyRequests, "rate_limited", "wait a moment before the next test")
			return
		}
		if err := alerts.SendTest(r.Context(), sub); err != nil {
			logger.Warn("Test alert failed", "error", err)
			writeSyncJSONError(w, http.StatusBadGateway, "alerts_unavailable", "the alert service did not accept the test")
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
}
