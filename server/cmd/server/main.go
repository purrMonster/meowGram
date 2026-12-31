package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"meowgram/server/internal/auth"
	"meowgram/server/internal/botauth"
	"meowgram/server/internal/chat"
	"meowgram/server/internal/config"
	"meowgram/server/internal/database"
	"meowgram/server/internal/fcm"
	"meowgram/server/internal/handler"
	"meowgram/server/internal/immich"
	"meowgram/server/internal/middleware"
	"meowgram/server/internal/ntfy"
	"meowgram/server/internal/ratelimit"
	"meowgram/server/internal/repository"
	"meowgram/server/internal/webpush"
)

func main() {
	// Initialize structured logger
	var logLevel slog.Level
	switch os.Getenv("LOG_LEVEL") {
	case "debug":
		logLevel = slog.LevelDebug
	case "warn":
		logLevel = slog.LevelWarn
	case "error":
		logLevel = slog.LevelError
	default:
		logLevel = slog.LevelInfo
	}

	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{
		Level: logLevel,
	}))
	slog.SetDefault(logger)

	// Load configuration strictly from environment variables
	cfg, err := config.Load()
	if err != nil {
		logger.Error("Failed to load environment configuration", "error", err)
		os.Exit(1)
	}

	logger.Info("Starting meowGram backend service",
		"domain", cfg.AppDomain,
		"port", cfg.Port,
		"environment", cfg.Environment,
		"cors_origins", cfg.CORSOrigins,
		"authelia_domain", cfg.AutheliaDomain,
		"authelia_issuer", cfg.AutheliaIssuer,
		"authelia_jwks_url", cfg.AutheliaJWKSURL,
		"sync_endpoint", cfg.SyncEndpoint,
		"health_endpoint", cfg.HealthEndpoint,
		"ws_endpoint", cfg.WSEndpoint,
	)

	// Initialize PostgreSQL connection pool and apply schema migrations
	db, err := database.Open(cfg.DatabaseURL, logger)
	if err != nil {
		logger.Error("Failed to connect to database or execute migrations", "error", err)
		os.Exit(1)
	}
	defer db.Close()

	// Initialize repository layers
	userRepo := repository.NewUserRepository(db)
	messageRepo := repository.NewMessageRepository(db)
	deviceRepo := repository.NewDeviceRepository(db)

	// Alert providers are independent and optional: one failing never affects
	// another, message storage or live delivery.
	providers := map[string]chat.PushPublisher{}
	if cfg.GoogleCredentials != "" {
		svc, err := fcm.NewService(context.Background(), logger, cfg.GoogleCredentials, deviceRepo)
		if err != nil {
			logger.Warn("Failed to initialize FCM service, FCM alerts will be disabled", "error", err)
		} else {
			providers["fcm"] = svc
			logger.Info("FCM Service initialized successfully")
		}
	} else {
		logger.Warn("GOOGLE_APPLICATION_CREDENTIALS not set; FCM alerts disabled")
	}
	var alerts *ntfy.Service
	if cfg.Ntfy.Enabled {
		svc, err := ntfy.NewService(ntfy.Config{BaseURL: cfg.Ntfy.BaseURL, TokenFile: cfg.Ntfy.TokenFile, TopicKeyFile: cfg.Ntfy.TopicKeyFile, Timeout: cfg.Ntfy.Timeout}, deviceRepo)
		if err != nil {
			logger.Error("Failed to initialize ntfy alerts", "error", err)
			os.Exit(1)
		}
		alerts = svc
		providers["ntfy"] = svc
		logger.Info("ntfy alerts enabled")
	}
	webPushDevices := repository.NewWebPushRepository(db)
	if cfg.WebPush.Enabled {
		svc, err := webpush.NewService(webpush.Config{KeyFile: cfg.WebPush.KeyFile, Subject: cfg.WebPush.Subject, Timeout: cfg.WebPush.Timeout}, deviceRepo, webPushDevices)
		if err != nil {
			logger.Error("Failed to initialize web push", "error", err)
			os.Exit(1)
		}
		cfg.WebPush.PublicKey = svc.PublicKey()
		providers["webpush"] = svc
		logger.Info("Web push enabled")
	}

	// Initialize the Real-Time Broadcast Hub
	var publisher chat.PushPublisher
	if len(providers) > 0 {
		publisher = chat.PushProviders{Logger: logger, Providers: providers}
	}
	hub := chat.NewHub(logger, publisher, ratelimit.New(cfg.RateLimits.MessagePerMinute, cfg.RateLimits.MessageBurst))
	hub.SetPushInterval(cfg.PushCoalesceInterval)
	hubCtx, hubCancel := context.WithCancel(context.Background())
	defer hubCancel()

	// Run Hub in its own dedicated background goroutine
	go hub.Run(hubCtx)

	// Initialize Authelia OIDC Token Verifier
	oidcVerifier, err := auth.NewOIDCVerifier(context.Background(), cfg)
	if err != nil {
		logger.Error("Failed to initialize OIDC verifier", "error", err)
		os.Exit(1)
	}

	// Setup multiplexer / router
	mux := http.NewServeMux()

	// Public health-check endpoints (standard + dynamic route)
	mux.HandleFunc("GET /healthz", handler.HealthHandler(cfg))
	mux.HandleFunc("HEAD /healthz", handler.HealthHandler(cfg))
	if cfg.HealthEndpoint != "/healthz" {
		mux.HandleFunc("GET "+cfg.HealthEndpoint, handler.HealthHandler(cfg))
		mux.HandleFunc("HEAD "+cfg.HealthEndpoint, handler.HealthHandler(cfg))
	}

	// Public sign-in settings for domain-free client builds (runbook §10.11).
	mux.HandleFunc("GET "+handler.ClientConfigPath, handler.ClientConfigHandler(cfg))

	// Protected WebSocket endpoint enforcing Authelia OIDC token verification & Hub broadcast
	verifyIdentity := auth.Middleware(oidcVerifier, userRepo, logger)
	userBudget := middleware.UserRateLimit(ratelimit.New(cfg.RateLimits.APIPerMinute, cfg.RateLimits.APIBurst))
	authMiddleware := func(next http.Handler) http.Handler { return verifyIdentity(userBudget(next)) }
	ticketStore := auth.NewWSTicketStore()
	conversations := handler.RevokingStore{ConversationStore: repository.NewConversationRepository(db), Tickets: ticketStore, Hub: hub}
	wsHandler := handler.WebSocketHandler(hub, messageRepo, ticketStore, cfg, logger)
	mux.Handle("/ws", wsHandler)
	if cfg.WSEndpoint != "/ws" {
		mux.Handle(cfg.WSEndpoint, wsHandler)
	}

	// Browser clients exchange their bearer token for a one-use WebSocket ticket.
	mux.Handle("POST /api/ws-ticket", handler.NoStore(authMiddleware(handler.WSTicketHandler(ticketStore, logger, conversations))))
	if cfg.WSTicketEndpoint != "/api/ws-ticket" {
		mux.Handle("POST "+cfg.WSTicketEndpoint, handler.NoStore(authMiddleware(handler.WSTicketHandler(ticketStore, logger, conversations))))
	}

	// Both message routes share bot authentication and API budgets; no other route admits Basic.
	var botGate *botauth.Gate
	if cfg.BotAuth.Enabled {
		directory, err := botauth.NewDirectory(cfg.BotAuth.Directory)
		if err != nil {
			logger.Error("Invalid bot directory configuration", "error", err)
			os.Exit(1)
		}
		botGate = &botauth.Gate{Directory: directory, Resolve: botauth.RepositoryResolver(repository.NewBotRepository(db)),
			Ingress: ratelimit.New(cfg.RateLimits.GlobalPerMinute, cfg.RateLimits.GlobalBurst),
			API:     ratelimit.New(cfg.RateLimits.APIPerMinute, cfg.RateLimits.APIBurst),
			Logger:  logger, Timeout: cfg.BotAuth.Directory.Timeout, TrustedProxies: cfg.BotAuth.TrustedProxies}
	}

	// Protected catch-up synchronization endpoint (UST-1.4.3)
	deviceHandler := authMiddleware(handler.PushDeviceHandler(deviceRepo))
	mux.Handle("PUT "+cfg.PushDeviceEndpoint, deviceHandler)
	mux.Handle("DELETE "+cfg.PushDeviceEndpoint, deviceHandler)

	if err := handler.RegisterSyncRoutes(mux, cfg.SyncEndpoint, messageRepo, logger, authMiddleware, botGate); err != nil {
		logger.Error("Failed to configure sync route", "error", err)
		os.Exit(1)
	}
	if err := handler.RegisterSendRoute(mux, cfg.SendEndpoint, hub.MessageService(messageRepo), cfg.IdempotencyRetention, authMiddleware, botGate); err != nil {
		logger.Error("Failed to configure message send route", "error", err)
		os.Exit(1)
	}
	handler.RegisterConversationRoutes(mux, cfg.ConversationsEndpoint, cfg.PrincipalsEndpoint, conversations, authMiddleware)

	if alerts != nil {
		handler.RegisterAlertRoutes(mux, alerts, logger, authMiddleware)
	}
	if cfg.WebPush.Enabled {
		handler.RegisterWebPushRoutes(mux, webPushDevices, logger, authMiddleware)
	}

	// Photos and videos are optional and never stop chat from starting.
	if cfg.Media.Enabled {
		photos, err := immich.New(immich.Config{APIURL: cfg.Media.APIURL, KeyFile: cfg.Media.KeyFile, CAFile: cfg.Media.CAFile})
		if err != nil {
			logger.Error("Failed to set up photos and videos", "error", err)
			os.Exit(1)
		}
		go checkImmich(photos, logger)
		media := &handler.Media{
			Files: photos, Uploads: repository.NewMediaRepository(db), Messages: messageRepo,
			Service: hub.MessageService(messageRepo), Logger: logger,
			ImageMaxBytes: cfg.Media.ImageMaxBytes, VideoMaxBytes: cfg.Media.VideoMaxBytes, Timeout: cfg.Media.UploadTimeout,
		}
		// One screen of photos would use up the API budget, so reading has its own.
		mediaBudget := middleware.UserRateLimit(ratelimit.New(cfg.RateLimits.MediaPerMinute, cfg.RateLimits.MediaBurst))
		media.Register(mux, authMiddleware, func(next http.Handler) http.Handler { return verifyIdentity(mediaBudget(next)) })
		share := &handler.Share{Keys: repository.NewShareKeyRepository(db), Chats: conversations, Media: media, Logger: logger}
		share.Register(mux, authMiddleware, userBudget)
	}

	// Global Middleware chain: RequestLogger -> CORS -> Mux
	var rootHandler http.Handler = mux
	rootHandler = middleware.GlobalRateLimit(ratelimit.New(cfg.RateLimits.GlobalPerMinute, cfg.RateLimits.GlobalBurst), cfg.HealthEndpoint)(rootHandler)
	rootHandler = middleware.CORS(cfg)(rootHandler)
	rootHandler = handler.ConversationBasicGuard(rootHandler, cfg.ConversationsEndpoint, cfg.PrincipalsEndpoint)
	rootHandler = middleware.RequestLogger(logger)(rootHandler)

	srv := &http.Server{
		Addr:         cfg.Address(),
		Handler:      rootHandler,
		ReadTimeout:  cfg.ReadTimeout,
		WriteTimeout: cfg.WriteTimeout,
		IdleTimeout:  cfg.IdleTimeout,
	}

	// Server startup failure channel
	serverErrors := make(chan error, 1)

	go func() {
		logger.Info("Server listening for incoming connections", "addr", srv.Addr)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			serverErrors <- err
		}
	}()

	// Graceful shutdown handling
	shutdown := make(chan os.Signal, 1)
	signal.Notify(shutdown, os.Interrupt, syscall.SIGTERM, syscall.SIGINT)

	select {
	case err := <-serverErrors:
		logger.Error("Fatal server startup failure", "error", err)
		os.Exit(1)

	case sig := <-shutdown:
		logger.Info("Shutdown signal received", "signal", sig.String())

		// Stop accepting new connections first, then disconnect WebSocket clients.
		// (Hijacked WebSocket connections are not tracked by srv.Shutdown.)
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()

		if err := srv.Shutdown(ctx); err != nil {
			logger.Error("Server forced shutdown with error", "error", err)
			_ = srv.Close()
		}

		hubCancel()
		select {
		case <-hub.Done():
		case <-ctx.Done():
		}

		logger.Info("meowGram server gracefully stopped")
	}
}

// checkImmich only reports: sharing starts to work as soon as Immich does.
func checkImmich(photos *immich.Client, logger *slog.Logger) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	major, err := photos.Check(ctx)
	switch {
	case err != nil:
		logger.Warn("Photos and videos will fail until Immich answers", "error", err)
	case major != 3 && major != 4:
		logger.Warn("This Immich version was not checked with meowGram", "major", major)
	default:
		logger.Info("Photos and videos enabled", "immich_major", major)
	}
}
