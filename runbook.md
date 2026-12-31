# meowGram Engineering Runbook & Architectural Decision Record (ADR)

> **Document Version**: 1.21.0
> **Status**: R2 API-only implementation and verification are complete on epic 2.5; its doc-fold and release integration await owner merges. See §§13–14 for evidence and rollout limits. Deployment has not been changed or re-verified by this work; prior deployment prerequisites in §§12.10–12.11 still apply.
> **Author**: Lead Developer / Antigravity IDE; §12 and corrections by Claude  
> **Last Updated**: 2026-10-22

> [!IMPORTANT]
> Statements in this runbook that the 2026-10-07 code review found to be inaccurate have been corrected in place and marked **⚠ Correction**; §§12.10–12.11 record code changes that are not yet deployed. Real domains have been replaced with `example.home.arpa` placeholders, per AGENTS.md ("No real domain in any tracked file"); real values belong in gitignored env files.

---

## 1. Executive Summary & TL;DR

meowGram is a cross-platform realtime cat-themed chat lounge organized as a monorepo consisting of a Go backend service, a Flutter cross-platform client (Web, Desktop, Mobile), and Docker Compose orchestration infrastructure.

### Architectural Mandate Updates
- **Backend OIDC Pivot (Epic 1.2)**: All custom local authentication, password storage, user registration, and local JWT issuance are completely eliminated in favor of **Authelia OpenID Connect (OIDC)**.
  Release 2 has an approved exception for directory-validated bot Basic Auth on
  message HTTP endpoints only. Identity, send and sync are implemented; live
  activation remains owner-gated and disabled by default. See [§13](#13-release-2-planning).
- **Client OIDC PKCE Integration (UST-1.2.3)**: The Flutter client implements the OAuth 2.0 Authorization Code Flow with Proof Key for Code Exchange (PKCE, RFC 7636). The client is purely public and stores **zero client secrets**.
- **Real-Time WebSocket Core (Epic 1.3 - UST-1.3.1, UST-1.3.3, UST-1.3.4)**:
  - In-memory Go `Hub` manages active client registries via synchronized channels (`register`, `unregister`, `broadcast`).
  - Strict **Persistence Before Broadcast**: Inbound messages are committed to PostgreSQL (`messages` table) before entering the broadcast pipeline, so nothing is broadcast that isn't stored. (This guarantees durability of accepted messages, not delivery: a frame lost on a dying socket before the server reads it is lost silently, since there is no client acknowledgement.)
  - Goroutine Isolation: Per-client `ReadPump` and `WritePump` goroutines guarantee Gorilla WebSocket concurrency safety and prevent head-of-line blocking.
  - **Dynamic Presence Broadcast**: `Hub` broadcasts active connected user rosters (`type: "presence"`) on client registration and unregistration.
- **Basic Chat UI Shell (UST-1.3.2)**:
  - Responsive Flutter UI powered by `flutter_bloc` managing the real-time message timeline, 50-message initial history hydration, and deduplication.
  - Mobile software keyboard safety with `SafeArea` and `MediaQuery.viewInsetsOf(context)`.
  - Dynamic `MessageBubble` styling distinguishing self messages (right-aligned, primary palette) from peer messages (left-aligned with `@username`) and system notices.
  - Automatic bottom scrolling triggered on inbound arrivals and outbound sends.
- **Responsive Adaptations & Offline Local Caching (UST-1.4.1 & UST-1.4.2)**:
  - Adaptive shell (`ResponsiveLayout`) switching between a persistent dual-pane layout for screens >= 800px (Desktop/Tablet) and, for screens < 800px (Mobile), the list of chats as the first screen with the chat opening over it (§19).
  - Hive NoSQL local storage (`hive_flutter`) enabling **Instant Offline Launch** (loading cached messages immediately on launch before live WebSocket connection).
  - Cache-to-Live Handoff: Seamless synchronization and deduplication between the offline Hive cache and live 50-message WebSocket bursts. **⚠ Correction**: the first frame is currently still blocked by auth refresh and Firebase setup in `main.dart` (§12, H6). ✅ **Fixed in 1.0.1**: only Hive and the stored session load before `runApp`; refresh, notifications, Firebase and background sync run afterwards.
- **Catch-Up Synchronization Pipeline (UST-1.4.3)**:
  - Dedicated REST endpoint `GET /api/messages/sync?after={iso8601_timestamp}&after_id={uuid}` querying messages with a stable `(created_at, id)` cursor (limit 500).
  - Client-side `SyncService` is triggered on WebSocket reconnection, uses the last cached chat message as its resume cursor, and pages until caught up. The backend background sync also follows every full page. Older timestamp-only cursors remain accepted for upgrade compatibility.
  - Strict timezone standardization: timestamps are normalized to UTC (`toUtc().toIso8601String()`) and parsed to UTC before executing PostgreSQL `TIMESTAMPTZ` comparisons.
  - Deduplicating merge in `ChatBloc`: incoming messages are deduplicated by PostgreSQL UUID against live WebSocket hydration bursts and active state, sorted chronologically, and persisted to Hive.
- **Post-Login UAT Hardening (Release 1)**:
  - **WebSocket Handshake Resilience**: Token signature verification directly against Authelia JWKS with trailing-slash normalization on `iss` and flexible audience verification (`aud`). **⚠ Correction**: the "flexible" audience check is a security hole; tokens with no `aud` or no `exp` are accepted (§12, H3). ✅ **Fixed in 1.0.1**: `exp` and `aud` are mandatory.
  - **Persistent Token Storage**: `flutter_secure_storage` encrypted Keychain/Keystore persistence with `first_unlock` accessibility, persisting across app backgrounding, termination, and device reboots.
  - **Friendly Username Extraction**: Prioritized hierarchy parsing `preferred_username` -> `name` -> `email prefix` -> `sub` from Authelia access tokens.
  - **Mock Data Elimination**: Ripped out hardcoded dummy presence members in favor of live presence rosters broadcasted over WebSocket.

---

## 2. Architectural Decisions & Design Rationale (ADR)

| Decision | Selected Technology / Pattern | Rationale & Alternatives Considered |
|---|---|---|
| **Client Auth Flow** | OAuth 2.0 Authorization Code with PKCE (RFC 7636) | Required for public clients where credentials cannot be embedded securely. Replaces legacy implicit flows with cryptographically bound `code_challenge` (S256). |
| **Desktop Redirect URI** | RFC 8252 Loopback HTTP (`http://127.0.0.1:8088/callback`) | Standard for native desktop apps on Windows/macOS/Linux. Eliminates OS custom URI scheme registry requirements during dev/testing. |
| **Web Redirect URI** | Host Origin (`Uri.base.origin`) | Seamless in-browser redirect on Web. URL inspection captures `code` and `state` parameters without local socket binding. **⚠ Correction**: not working; the URL is inspected before the browser opens and the PKCE verifier is lost on the redirect page load (§12, H7). ✅ **Fixed in 1.0.1**: same-tab redirect with PKCE state in `sessionStorage`; the code is exchanged on startup. |
| **Mobile Redirect URI** | Custom URL Scheme (`meowgram://callback`) | Deep link interception via `app_links` on iOS and Android. Replaces loopback sockets on mobile OSes. |
| **Token Transport to WS** | Authenticated ticket exchange (`POST /api/ws-ticket`) | The client exchanges its access token for a random, one-use 30-second ticket; only the ticket appears in the WebSocket URL. The ticket is hashed in server memory and consumed atomically. |
| **Auth State Management** | `AuthController` with `refreshListenable` GoRouter | Declarative route protection. Automatically redirects `/login` -> `/chat` on token acquisition and `/chat` -> `/login` on expiry/logout. |
| **Secure Token Persistence** | `flutter_secure_storage` (`TokenStorage`) | Persists tokens to iOS Keychain (`first_unlock`) and Android KeyStore immediately upon PKCE exchange. Restores session on app startup and foregrounding (`WidgetsBindingObserver`). |
| **Username Claim Resolution** | Token Claim Hierarchy | Resolves user display name from `preferred_username` -> `name` -> `email prefix` -> `sub` UUID fallback, preventing raw Authelia UUIDs in the UI. |
| **Chat Timeline State** | `flutter_bloc` (`ChatBloc`) | Unidirectional data flow cleanly separating WebSocket stream listening from UI presentation. Decouples event handling (history bursts, real-time broadcasts) from rendering. |
| **Responsive Breakpoint** | 800.0 Logical Pixels (`LayoutBuilder`) | Standard split point for tablets/desktops vs smartphones. Screens >= 800px show dual-pane (Sidebar + Chat); screens < 800px show the list first, and a chat over it (§19). |
| **Local Cache Database** | `hive_flutter` (`HiveLocalMessageRepository`) | Chosen over `sqflite` for unified cross-platform support across Web (IndexedDB), Windows, macOS, Linux, Android, and iOS without requiring C/FFI toolchains or WebAssembly build glue. |
| **Cache-to-Live Handoff** | Two-stage initialization in `ChatBloc` | Stage 1 loads cached messages from Hive instantly (zero UI wait). Stage 2 connects WebSocket and deduplicates against the 50-message server burst using PostgreSQL UUIDs. |
| **Catch-Up Synchronization** | Dedicated REST Endpoint (`GET /api/messages/sync`) | Fills message gaps after extended offline durations without overloading the initial WebSocket upgrade frame. Capped at 500 records per request to prevent payload bloat. |
| **Timezone Standardization** | ISO 8601 UTC / RFC 3339 (`.UTC()`) | Client exports `createdAt.toUtc().toIso8601String()`; Go backend normalizes any offset to UTC before querying PostgreSQL `TIMESTAMPTZ` column. Prevents timezone drift across global clients. |
| **Release 1 Packaging** | Multi-Platform Scripts (`build_all.ps1` / `build_all.sh`) | Unified build scripts inject production `--dart-define` flags targeting `example.home.arpa`, producing Web, Android (APK/AAB), Windows, macOS, and iOS bundles. |
| **Android Keystore Separation** | Git-ignored `key.properties` & `*.jks` | Cryptographic signing keys remain strictly local/CI-injected; `build.gradle.kts` gracefully falls back to debug signing when `key.properties` is absent. |
| **Backend Docker Packaging** | Multi-stage static Alpine image (`meowgram:1.0.0`) | Stripped, non-root 8.7MB container embedding migrations, healthcheck, and CA certificates for production orchestration. |
| **Time Formatting** | `intl` (`DateFormat.jm()`) | Standardized localized time representation across Web and native mobile/desktop platforms. |
| **Mobile Keyboard Adaptation** | `SafeArea` + `viewInsets` in `ChatInputBar` | Prevents software keyboard from overlapping chat input bar on Android/iOS without double-padding on Web/Desktop. |
| **Message Ordering Guarantee** | Chronological Sorting & In-Memory Deduplication | Re-sorts by `createdAt` ascending and deduplicates by PostgreSQL UUID to guarantee deterministic ordering across network jitters. |
| **Token Refresh Lifecycle** | Proactive Background Timer (`expiresAt - 60s`) | Silently exchanges `refresh_token` for a fresh `access_token` prior to expiration, preventing WebSocket disconnects during active chat. **⚠ Correction**: any refresh failure, including being offline, triggers `logout()`, and timer and app-resume refreshes can race (§12, H6). ✅ **Fixed in 1.0.1**: refresh is single-flight, and only an HTTP 400/401 rejection ends the session; network errors retry. **2026-12-28**: Authelia gives meowGram a 1-year refresh token that it replaces on every refresh, and a replaced token used again ends the session (fleet `purrbrews-containers` PR 222). On the web, windows of one origin (the Home Screen app, browser tabs) share the stored tokens, so refreshes take turns under a Web Lock (`platform/refresh_lock_web.dart`) and a window that finds newer tokens stored takes them instead of refreshing. |
| **Backend OIDC Verifier** | JWKS Remote KeySet + strict API audience | Cryptographically verifies signed JWT access tokens against Authelia's JWKS and requires `sub`, `exp`, and one configured API audience. The OIDC client ID is never an API audience. Authelia must issue JWT access tokens with the API audience. |
| **Broadcast Engine** | Go In-Memory `Hub` with Goroutine Channels | Highly performant, zero external messaging broker (Redis/RabbitMQ) dependency needed for single-node core. Suited to household scale; no load testing has been done, so throughput claims are unverified. |
| **Real-Time Presence** | Hub Presence Frames (`type: "presence"`) | Dynamically tracks connected clients and broadcasts online roster on join/disconnect, eliminating hardcoded mock member lists. |
| **Write Durability** | **Persistence Before Broadcast** | `ReadPump` saves message to PostgreSQL *before* queueing into `hub.Broadcast`. If the database write fails or client drops mid-flight, uncommitted state never corrupts peer chat streams. |
| **Socket Thread Safety** | Gorilla WebSocket `ReadPump` & `WritePump` Split | Gorilla `*websocket.Conn` forbids concurrent writer calls. Isolating socket writes exclusively to `WritePump` while reads run on `ReadPump` eliminates data races without coarse mutex locks. |
| **Backpressure Protection** | Non-blocking Broadcast with Channel Eviction | `Hub` uses `select { case client.send <- msg: default: unregister }` with a 256-frame buffered channel. Slow or stalled clients cannot block the main broadcast loop or lag other peers. |
| **Ingress Path-Based Routing** | Traefik Router Rules (`PathPrefix`) + Priority | Evaluates backend routes (`/ws`, `/api`, `/healthz`) with priority 100 before frontend catch-all router on shared host domains. |
| **Database Migrations** | `golang-migrate/migrate/v4` | Automated `.up.sql` migrations executed on server container initialization. |
| **Root Route Auto-Login** | `GoRouter` Redirect | Automatically routes authenticated users hitting `/` directly to `/chat`, preventing dead-ends. |
| **Background Sync** | `workmanager` (opt-in, Android only) | Periodically checks the REST `sync` endpoint and shows one "new messages" notification. **1.0.1**: off unless built with `--dart-define=ENABLE_BACKGROUND_SYNC=true`; never opens the Hive cache from the background isolate (Hive is not multi-isolate safe); keeps its own cursor in secure storage. Not on iOS (needs BGTaskScheduler setup; Apple discourages polling). |
| **Local Notifications** | `flutter_local_notifications` | OS alerts for **live chat from other people while the app is in the background** (1.0.1; previously every frame, including the 50-message history burst, notified). Android, iOS, macOS. |
| **Push Notifications** | Firebase Cloud Messaging (FCM) topics | Chosen over direct APNs (see §10.9). **1.0.1**: content-free payload, coalesced and collapsed; subscribe only while signed in. Per-device tokens are the planned replacement for topics. |

---

## 3. Real-Time WebSocket Core Architecture (Epic 1.3)

```
                            ┌──────────────────────────────────────────────┐
                            │               PostgreSQL                     │
                            │           (Table: `messages`)                │
                            └──────────────────────▲───────────────────────┘
                                                   │
                                      (1) Save Message (SQL INSERT)
                                                   │
 ┌──────────────────────┐        ┌─────────────────┴────────┐       ┌──────────────────────┐
 │ Client A (WebSocket) │        │ Client A ReadPump (Go)   │       │ Client B (WebSocket) │
 └──────────┬───────────┘        └────────────┬─────────────┘       └──────────▲───────────┘
            │                                 │                                │
      JSON Message                       (2) Enqueue                           │
            │                                 │                           JSON Message
            ▼                                 ▼                                │
  [ Gorilla WebSocket ] ───────►    [ Hub.Broadcast Channel ]                  │
                                              │                                │
                                         (3) Fan-out                           │
                                              ▼                                │
                                    ┌───────────────────┐                      │
                                    │ Client B Send Ch  │ ─────────────────────┘
                                    │ (buffered: 256)   │    (4) Client B WritePump
                                    └───────────────────┘
```

### 3.1 Concurrency Model & Channel Synchronization
- **`Hub.Run(ctx context.Context)`**:
  - Runs in a background goroutine started during server initialization.
  - Listens on `Register` (`chan *Client`), `Unregister` (`chan *Client`), and `Broadcast` (`chan *model.WSMessage`).
  - Maintains private `clients map[*Client]bool` safely confined to its single goroutine event loop.
- **`Client.ReadPump()`**:
  - Bound to WebSocket read loop. Enforces `pongWait` (60s), `maxMessageSize` (**512 KB**, i.e. `512 * 1024`; there is no smaller app-level text cap), and `SetReadDeadline`.
  - Accepts either a raw text frame or a JSON envelope `{"text_content": "Hello!"}`. Any `type` field sent by the client is ignored.
  - Injects verified `sender_id` (Authelia `sub`) and triggers `messageRepo.Create(...)`.
  - Upon successful DB insert, sends message payload to `hub.Broadcast`.
  - Defers `hub.Unregister` and `conn.Close()` on socket termination.
- **`Client.WritePump()`**:
  - Exclusively handles all socket write operations.
  - Listens to `client.Send` channel and `ticker` (ping interval 54s).
  - Encodes payloads into WebSocket JSON text frames and sends ping control frames to keep network connections alive.
  - **Batching**: messages already queued in `send` are flushed into the *same* text frame, separated by `\n`. Clients must split frames on newlines before JSON-decoding (`ChatWebSocketService._handleIncomingData` does).

### 3.2 Database Schema: Messages Table (`migrations/000002_create_messages_table.up.sql`)

**⚠ Correction**: the previous snippet here did not match the migration file. This is the actual SQL:

```sql
-- Ensure users.authelia_sub has an explicit UNIQUE constraint for foreign key linkage
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'uq_users_authelia_sub'
    ) THEN
        ALTER TABLE users ADD CONSTRAINT uq_users_authelia_sub UNIQUE (authelia_sub);
    END IF;
END $$;

-- Persistent message ledger
CREATE TABLE IF NOT EXISTS messages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    sender_id VARCHAR(255) NOT NULL REFERENCES users(authelia_sub) ON DELETE CASCADE,
    text_content TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_messages_created_at ON messages (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_messages_sender_id ON messages (sender_id);
```

Notes:
- Migration 000001 already creates the unique index `idx_users_authelia_sub`, so `authelia_sub` ends up with **two** unique indexes.
- `ON DELETE CASCADE` means deleting a user deletes their entire message history.
- `users.username` is `VARCHAR(100)`: a longer `preferred_username` makes auto-provisioning fail with HTTP 500.

### 3.3 WebSocket JSON Protocol Specification
- **Inbound Client Frame** (a plain text frame is also accepted):
  ```json
  {
    "text_content": "Purr purr! Hello meowGram lounge."
  }
  ```
- **Outbound Broadcast Frame**:
  ```json
  {
    "type": "chat",
    "id": "7f8b91a2-3c4d-5e6f-7a8b-9c0d1e2f3a4b",
    "sender_id": "usr_authelia_sub_12345",
    "username": "sir_purrsalot",
    "text_content": "Purr purr! Hello meowGram lounge.",
    "created_at": "2026-10-03T12:30:00Z"
  }
  ```
- **Other frame types**: `system` (join/leave notices, no `id`), `presence` (`users: [{username, sub, is_online}]`, broadcast to everyone, so every member's Authelia `sub` is visible to all clients), `error` (sent to the sender when the DB write fails), `history`.
- **Connection Hydration (Recent History)**:
  On successful upgrade and registration, the server streams the last 50 persisted messages to the connecting client formatted as `"type": "history"`. Because registration happens first, the client's own "pounced into the lounge" `system` notice (timestamped *now*) and the `presence` frame usually arrive **before** the history burst.

---

## 4. Cross-Platform Redirect URI Mechanics & Tradeoffs

```
                  ┌────────────────────────────────────────┐
                  │          Authelia OIDC Login           │
                  │       (System Default Browser)         │
                  └──────────────────┬─────────────────────┘
                                     │
                    Redirect with ?code=...&state=...
                                     │
           ┌─────────────────────────┴─────────────────────────┐
           ▼                                                   ▼
   [Web Platform]                                    [Desktop / Native]
   - Redirects to current browser origin             - Redirects to http://127.0.0.1:8088/callback
   - Web application captures query params           - Ephemeral Loopback HttpServer captures GET
   - No local socket binding required                - Renders success HTML, closes server
```

### Windows vs. Web Platform Differences:
1. **Web (`kIsWeb`)**:
   - Redirect URI default: Current browser origin (`Uri.base.origin`).
   - Callback mechanism: Native browser navigation updates the address bar with `code` and `state`.
   - **⚠ Correction (does not work today)**: `OidcPlatformWebHelper.listenForAuthCode` reads `Uri.base` synchronously *before* the browser is launched, so it returns `null` at once and login reports "cancelled". When Authelia redirects back, the page reloads, the in-memory PKCE verifier is gone, and no startup code exchanges the `code`. The `state` check is also skipped when `state` is absent. The fix is to persist verifier and state in `sessionStorage`, redirect in the same tab, and handle `?code=` at startup. ✅ **Fixed in 1.0.1**: implemented exactly this way (`oidc_platform_web.dart`, `AuthController.initialize`); a missing or mismatched `state` is rejected.
2. **Desktop (Windows, macOS, Linux)**:
   - Redirect URI default: `http://127.0.0.1:8088/callback`.
   - Callback mechanism: Ephemeral local loopback server (`HttpServer.bind(InternetAddress.loopbackIPv4, 8088)`) listens for the redirect, responds with a confirmation HTML page, and yields the authorization code. The port is **fixed** at 8088 (not dynamically allocated). Any request to `/callback` with a wrong `state` aborts the login, and the error page interpolates the `error` query parameter into HTML without escaping.
   - **Tradeoff**: Windows loopback requires firewall permission for loopback interface (typically granted automatically for `127.0.0.1`). If custom protocol schemes (e.g. `meowgram://`) are preferred in production, an MSIX package or Windows registry registration (`HKEY_CURRENT_USER\Software\Classes\meowgram`) must be configured.

---

---

## 5. Flutter Real-Time Chat Shell Architecture (UST-1.3.2)

```
       ┌────────────────────────────────────────────────────────┐
       │                 ChatWebSocketService                   │
       │    (Streams: messageStream, statusStream; sink.add)    │
       └───────────────────────────▲────────────────────────────┘
                                   │  Streams & Commands
                                   ▼
       ┌────────────────────────────────────────────────────────┐
       │                       ChatBloc                         │
       │  - Events: Connect, Received, Send, StatusChanged       │
       │  - State: messages, status, lastError, connectedUrl    │
       │  - Deduplication: by PostgreSQL UUID                   │
       │  - Ordering: strictly ascending by createdAt           │
       └───────────────────────────▲────────────────────────────┘
                                   │  BlocBuilder / BlocConsumer
                                   ▼
       ┌────────────────────────────────────────────────────────┐
       │                      ChatScreen                        │
       │  - Timeline: ListView.builder with ScrollController    │
       │  - Auto-scrolling: triggers on inbound & outbound msgs │
       │  - Bubbles: MessageBubble (Self: right/primary,        │
       │             Peers: left/@username, System: pills)      │
       │  - Input: ChatInputBar (SafeArea + viewInsets aware)   │
       └────────────────────────────────────────────────────────┘
```

### 5.1 New Flutter Dependencies Added
- **`flutter_bloc: ^9.1.1`** (with `bloc: ^9.2.1`): Implements unidirectional data flow for WebSocket streams, separating transport mechanics from widget rendering.
- **`intl: ^0.20.3`**: Provides standardized, localized time formatting (`DateFormat.jm()`) for message timestamps across Web, Desktop, and Mobile.

### 5.2 Responsive Software Keyboard Handling
Mobile software keyboards require dynamic layout insets to avoid obstructing the chat input bar:
- `Scaffold(resizeToAvoidBottomInset: true)` naturally contracts viewport height when the keyboard activates.
- `ChatInputBar` leverages `SafeArea(top: false, bottom: !isKeyboardOpen)` and checks `MediaQuery.viewInsetsOf(context).bottom > 0` to adjust vertical padding dynamically.
- Desktop and Web platforms experience zero layout shift because `viewInsets.bottom` remains `0`.

### 5.3 Auto-Scrolling Mechanics
`ScrollController` is bound to the `ListView.builder`. `BlocConsumer.listener` detects when `state.messages.length > _lastMessageCount` (e.g. during initial 50-message history hydration burst or live broadcast arrivals) and automatically invokes `_scrollToBottom()`, animating smoothly with `Curves.easeOutCubic`.

---

---

## 6. Responsive Shell & Local Offline Caching Architecture (UST-1.4.1 & UST-1.4.2)

```
       ┌────────────────────────────────────────────────────────┐
       │                Local Storage (Hive Box)                │
       │        (IndexedDB on Web, Binary Box on Native)        │
       └───────────────────────────▲────────────────────────────┘
                                   │  1. Instant Cached Messages
                                   ▼
       ┌────────────────────────────────────────────────────────┐
       │                       ChatBloc                         │
       │  Stage 1: Load cache immediately -> render UI          │
       │  Stage 2: Connect WebSocket -> hydrate 50 msgs burst   │
       │  Deduplication: by PostgreSQL UUID; re-sort by time    │
       │  Background Sync: write incoming frames to Hive box    │
       └───────────────────────────▲────────────────────────────┘
                                   │
                                   ▼
       ┌────────────────────────────────────────────────────────┐
       │              ResponsiveLayout (LayoutBuilder)          │
       │  Breakpoint: 800.0 logical pixels                      │
       ├───────────────────────────┬────────────────────────────┤
       │   Width >= 800px (Desktop)│    Width < 800px (Mobile)  │
       │   Persistent Dual-Pane    │    Single-Pane Stacked     │
       │   [Sidebar] + [ChatScreen]│    [Sidebar] > [ChatScreen]│
       └───────────────────────────┴────────────────────────────┘
```

### 6.1 Responsive Breakpoint & Layout Logic
- **Breakpoint**: `800.0` logical pixels evaluated via `LayoutBuilder`.
- **Desktop/Tablet Mode (`>= 800px`)**:
  - Persistent left `Sidebar`, a 360px glass column since §19.
  - Channels directory (`# general-lounge`, `# cat-memes`, `# treat-discussions`, …). **⚠ Correction**: these rooms and their unread counts are hardcoded mock data in `sidebar.dart`. The backend has a single room; selecting another room only changes the header text. ✅ **Fixed in 1.0.1**: the sidebar lists only the real lounge.
  - Who is in the lounge: until §19 a list with status dots, since then the cats on the lounge's card.
  - User profile badge in footer with logout action.
  - Main chat viewport (`ChatScreen`) fills remaining horizontal space.
- **Mobile Mode (`< 800px`)**:
  - `Sidebar` as the first screen, `ChatScreen` over it. Before §19: `ChatScreen`, with `Sidebar` in a modal `Drawer`.

### 6.2 Local Storage Strategy (Hive vs. sqflite)
- **Technology Chosen**: `hive: ^2.2.3` and `hive_flutter: ^1.1.0`.
- **Why Hive?**:
  - `sqflite` requires native C SQLite compilation (not supported on Web without complex WASM toolchains and worker files).
  - `hive` provides unified key-value NoSQL storage using IndexedDB on Web and memory-mapped binary files on Windows, macOS, Linux, Android, and iOS.
  - Zero platform-specific native C FFI dependencies.
- **Interface Contract**: `LocalMessageRepository` with production `HiveLocalMessageRepository` and test `MemoryLocalMessageRepository`.

### 6.3 Cache-to-Live Handoff & Synchronization Mechanics
- **Two-Stage Initialization**:
  1. On launch, `ChatBloc` dispatches `ChatInitializeRequested`. It queries `localRepo.getCachedMessages()` and immediately emits `isLoadedFromCache: true`. The UI renders instant history without waiting for network handshakes.
  2. In the background, `socketService.connect()` establishes the WebSocket connection. The backend streams the latest 50 messages (`SendHistory`).
- **Conflict Resolution & Deduplication**:
  - Incoming server messages are checked against existing items by PostgreSQL UUID (`ChatMessage.id`).
  - Duplicate frames are discarded; new frames are appended and re-sorted ascending by `createdAt`.
  - Inbound messages are saved to Hive asynchronously in the background (`unawaited(_localRepo.saveMessage(incoming))`).
- **⚠ Known limitations**:
  - `system`/`error` frames (no `id`) are cached too, under synthetic keys, and accumulate forever.
  - The Hive box is never pruned and **never cleared on logout**: the next user on a shared device, or the same browser profile on web, sees the previous user's history.
  - `getCachedMessages()`/`getNewestMessage()` decode and sort the whole box every call, so cost grows with history size.
  - `ChatInitializeRequested` is dispatched twice (by `ResponsiveLayout` and by `ChatScreen`), and again whenever the window crosses the 800 px breakpoint.
  - `ChatState ==` compares only list *lengths*, so same-length changes (e.g. a roster swap) are swallowed by Bloc.
  - There is no automatic WebSocket reconnect: after a drop, only the manual refresh button reconnects.
- ✅ **Fixed in 1.0.1**: only server-confirmed chat messages are cached (legacy junk purged); the cache is capped at 2,000 and cleared on logout; init is idempotent; `ChatState` compares contents; the socket reconnects with backoff (1–30 s), on resume and after a token refresh. The full-box decode remains, but is bounded by the cap.

---

## 7. Catch-Up Synchronization Architecture (UST-1.4.3)

```
┌──────────────┐          ┌─────────────┐        ┌─────────────┐       ┌────────────┐       ┌────────────┐
│ WebSocket    │          │ SyncService │        │ Hive Cache  │       │ ChatBloc   │       │ Go Backend │
│ Service      │          │ (Client)    │        │ Repository  │       │ State      │       │ REST API   │
└──────┬───────┘          └──────┬──────┘        └──────┬──────┘       └─────┬──────┘       └─────┬──────┘
       │                         │                      │                    │                    │
       │ (1) Status: connected   │                      │                    │                    │
       ├────────────────────────►│                      │                    │                    │
       │                         │ (2) getNewestMessage │                    │                    │
       │                         ├─────────────────────►│                    │                    │
       │                         │◄─────────────────────┤                    │                    │
       │                         │     DateTime?        │                    │                    │
       │                         │                      │                    │                    │
       │                         │ (3) GET /api/messages/sync?after={UTC_ISO}&after_id={UUID}│       │
       │                         ├───────────────────────────────────────────────────────────────►│
       │                         │                                           │                    │ (4) created_at > $1
       │                         │                                           │                    │ OR (created_at = $1 AND id > $2)
       │                         │                                           │                    │     LIMIT 500
       │                         │◄───────────────────────────────────────────────────────────────┤
       │                         │     JSON: List<Message>                   │                    │
       │                         │                                           │                    │
       │                         │ (5) SyncCompleted(messages)               │                    │
       │                         ├──────────────────────────────────────────►│                    │
       │                         │                      │                    │                    │
       │                         │                      │                    │ (6) Deduplicate by │
       │                         │                      │                    │     PostgreSQL UUID│
       │                         │                      │                    │     Sort Chrono ASC│
       │                         │                      │ (7) saveMessages   │                    │
       │                         │                      │◄───────────────────┤                    │
       │                         │                      │     (batch Hive)   │                    │
       │                         │                      │                    │                    │
```

### 7.1 Gap Analysis & The Need for Catch-Up Sync
- **The Problem**: When a user was offline for minutes or hours (e.g. laptop closed or device in airplane mode), dozens or hundreds of messages may have been broadcast. The default WebSocket reconnection handshake emits a burst of the 50 most recent messages (`SendHistory(ctx, 50)`). If more than 50 messages were sent while offline, a permanent gap remains between the user's latest local message and the 50-message burst.
- **The Solution**: A dedicated REST endpoint (`GET /api/messages/sync?after={timestamp}&after_id={uuid}`) lets the client page through messages after a stable timestamp and UUID cursor, up to 500 messages per request.
- **Cursor and paging**: The cursor is `(created_at, id)` so messages sharing a timestamp are not skipped. The client captures the newest cached chat message before reconnecting and requests pages until one is shorter than 500 messages. Failed pages retain the cursor and retry after 15 seconds.

### 7.2 Endpoint Contract & Timezone Standardization
- **Endpoint**: `GET /api/messages/sync?after={iso8601_timestamp}&after_id={uuid}`
- **Security**: HTTP sync and ticket exchange require an Authelia OIDC Bearer token (`Authorization: Bearer <token>`). The WebSocket authenticates with the short-lived one-use ticket from `POST /api/ws-ticket`; access tokens are never accepted in its URL.
- **Query Parameters**: `after` (mandatory, ISO 8601 / RFC 3339 formatted); `after_id` (optional UUID used to disambiguate messages with the same timestamp; omitted for old timestamp-only cursors).
- **Timezone Standardization Architecture**:
  - **Client**: `newest.createdAt.toUtc().toIso8601String()` produces RFC 3339 with `Z` suffix (e.g. `2026-10-03T13:40:00.123456Z`).
  - **URL Encoding**: `Uri.replace(queryParameters: {'after': afterIso})` safely percent-encodes colons and plus signs.
  - **Go Backend Parser (`ParseSyncTimestamp`)**: Supports `RFC3339Nano`, `RFC3339`, ISO variants, and numeric epoch timestamps. Resolves space-encoded `+` characters in timezone offsets. **⚠ Correction**: the `2006-01-02 15:04:05` (space-separated) layout can never match, because the `+`-restoration step rewrites the space first. Verified: `"2026-10-03 13:40:00"` → error. ✅ **Fixed in 1.0.1**: only a trailing ` HH:MM` after a `T` time is treated as an offset.
  - **Database Query**: Converted to `.UTC()` before parameter binding (`$1`). PostgreSQL stores `created_at` as `TIMESTAMPTZ` (UTC internally); pagination compares `created_at`, then UUID, with the same ordering as the client timeline.
- **Response**: Array of message objects `[]*model.Message` serialized as JSON (HTTP 200 OK).

### 7.3 Conflict Resolution & In-Memory Deduplication
- Because both the WebSocket hydration burst (50 messages) and the REST sync response can deliver overlapping messages, `ChatBloc` uses PostgreSQL UUID (`ChatMessage.id`) as a unique deduplication key:
  1. Messages already present in `state.messages` are filtered out.
  2. Non-duplicate messages are merged into the timeline.
  3. The timeline is re-sorted chronologically ascending (`createdAt.compareTo`).
  4. Only newly discovered messages are batch persisted to local Hive storage (`_localRepo.saveMessages(newMessages)`).

---

## 8. Environment & Compile-Time Configuration Contract

### Backend Environment Variables (`deploy/.env.example` / `.env`)

| Variable | Dev Default | Staging/Prod Example | Description |
|---|---|---|---|
| `APP_DOMAIN` | `localhost` | `meow.example.home.arpa` | Primary routing domain. Injected into Traefik host rules and link generation. |
| `ENVIRONMENT` | `development` | `production` | Environment tier (`development`, `staging`, `production`). |
| `APP_ENV` | `development` | `production` | Alias for `ENVIRONMENT`. |
| `LOG_LEVEL` | `debug` | `info` | Minimum log verbosity (`debug`, `info`, `warn`, `error`). |
| `USE_SECURE_SCHEMES` | `false` | `true` | Enforces `https://` and `wss://` protocols. |
| `HOST_HTTP_PORT` | `127.0.0.1:8080` | `127.0.0.1:8080` | Loopback host binding for the backend. |
| `HOST_WEB_PORT` | `127.0.0.1:8081` | `127.0.0.1:8081` | Loopback host binding for the Flutter web client. |
| `HTTP_PORT` | `8080` | `8080` | Internal container port bound by the Go HTTP server. |
| `WS_PORT` | `8080` | `8080` | WebSocket endpoint port (unified with `HTTP_PORT` over `/ws`). |
| `API_BASE_URL` | *(Computed)* | `https://meow.example.home.arpa` | Full REST API base URL override. |
| `WS_BASE_URL` | *(Computed)* | `wss://meow.example.home.arpa/ws` | Full WebSocket base URL override. |
| `WS_ENDPOINT` | `/ws` | `/ws` | WebSocket upgrade route path. |
| `WS_TICKET_ENDPOINT` | `/api/ws-ticket` | `/api/ws-ticket` | Authenticated endpoint that issues short-lived one-use WebSocket tickets. |
| `SYNC_ENDPOINT` | `/api/messages/sync` | `/api/messages/sync` | Catch-up synchronization REST route path. |
| `HEALTH_ENDPOINT` | `/healthz` | `/healthz` | Health check probe route path. |
| `AUTHELIA_DOMAIN` | `localhost:9091` | `auth.example.home.arpa` | FQDN or host:port for Authelia OIDC identity provider. |
| `AUTHELIA_ISSUER` | *(Derived)* | `https://auth.example.home.arpa` | Base Issuer URL for Authelia OIDC provider. Derived from `AUTHELIA_DOMAIN`. |
| `AUTHELIA_ISSUER_URL` | *(Derived)* | `https://auth.example.home.arpa` | Alias for `AUTHELIA_ISSUER`. |
| `AUTHELIA_CLIENT_ID` | `meowgram` | `meowgram` | Public OIDC client ID. The Authelia registration in `purrbrews-containers` must be aligned before deploying this branch. |
| `AUTHELIA_AUDIENCE` | `http://localhost:8080` | `https://meow.example.home.arpa` | Required API audience. The backend accepts only this value; do not set it to the OIDC client ID. Configure Authelia to issue signed JWT access tokens with this audience. |
| `AUTHELIA_DOMAIN` | *(unset)* | `auth.example.home.arpa` | Also widens issuer matching to `http(s)://<domain>`. Passed through by Compose. |
| `GOOGLE_APPLICATION_CREDENTIALS` | *(unset)* | `/run/secrets/fcm-service-account.json` | Path to FCM service-account JSON. Compose passes the path and mounts `deploy/secrets` read-only. |
| `MIGRATIONS_PATH` | `/migrations` (image) | `/migrations` | Directory of `golang-migrate` SQL files; migrations run at every startup. |
| `READ_TIMEOUT_SECONDS` / `WRITE_TIMEOUT_SECONDS` / `IDLE_TIMEOUT_SECONDS` | `15` / `15` / `60` | same | `http.Server` timeouts. |
| `MEDIA_*`, `IMMICH_*` | off | deployment-specific | Photos and videos, see the [media contract](docs/releases/release-3/media-contract.md). The API key is read from `IMMICH_API_KEY_FILE` on the server, never from a client define. |
| `NTFY_*`, `PUSH_COALESCE_INTERVAL` | off | deployment-specific | iPhone alerts, see the [alerts contract](docs/releases/release-3/alerts-contract.md). |
| `WEB_PUSH_*` | off | deployment-specific | Notifications in browsers and Home Screen apps, see the [Web Push contract](docs/releases/release-3/web-push-contract.md). |
| `AUTHELIA_JWKS_URL` | *(Derived)* | `https://auth.example.home.arpa/jwks.json` | URL for Authelia public keys (JWKS). Derived from `AUTHELIA_ISSUER`. |
| `POSTGRES_USER` | `meowgram` | `meowgram_prod` | PostgreSQL user account. |
| `POSTGRES_PASSWORD` | `meowgram_secret_dev...` | *(Strong secret)* | PostgreSQL password. |
| `POSTGRES_DB` | `meowgram` | `meowgram` | PostgreSQL database name. |
| `DATABASE_URL` | `postgres://...` | `postgres://...` | Full connection string for Go backend. |
| `CORS_ORIGINS` | *(Derived: local origins in development; HTTPS app origin in staging/production)* | `https://meow.example.home.arpa` | Comma-separated allow-list. Set explicitly when serving the app from another origin. |
| `TRAEFIK_ENTRYPOINTS` | `web` | `web` / `websecure` | Traefik entrypoint(s) used by the backend and web routers. |
| `BACKUP_RETENTION_DAYS` | `14` | `14` or more | Number of days of local PostgreSQL backups to retain. |

### Flutter Client Environment Variables & `.env` Controllability

All endpoints are **compile-time only**, set via `--dart-define-from-file=<file>` or `--dart-define=KEY=VAL`. **⚠ Correction**: there is no `AppConfig.initialize()` and no runtime `.env` loading; a `.env` file placed next to the app has no effect.

- `OIDC_SCOPES` appears in the example files but is **not read**; scopes are hardcoded in `AppConfig.oidcScopes`.
- Never put secrets in `--dart-define`: they are compiled into every binary and into the web JavaScript. The Immich key lives on the server only.

| Variable / Flag | Dev Default | Description |
|---|---|---|
| `APP_DOMAIN` | `localhost` | Target backend host domain. |
| `HTTP_PORT` | `8080` | Target backend HTTP port. |
| `APP_ENV` | `development` | Runtime environment name (`development`, `staging`, `production`). |
| `USE_SECURE_SCHEMES` | `false` | Whether to force `https://` and `wss://`. |
| `API_BASE_URL` | *(Computed)* | Direct override for HTTP REST API base URL. |
| `WS_BASE_URL` | *(Computed)* | Direct override for WebSocket base URL. |
| `WS_ENDPOINT` | `/ws` | WebSocket relative route path. |
| `WS_TICKET_ENDPOINT` | `/api/ws-ticket` | Authenticated endpoint for short-lived WebSocket tickets. |
| `SYNC_ENDPOINT` | `/api/messages/sync` | Catch-up sync endpoint path or full URL. |
| `HEALTH_ENDPOINT` | `/healthz` | Health check endpoint path or full URL. |
| `AUTHELIA_DOMAIN` | `localhost:9091` | Authelia identity provider domain. Setting this auto-derives all OIDC endpoints! |
| `AUTHELIA_ISSUER_URL` | *(Derived)* | Authelia OIDC base issuer URL for discovery. |
| `AUTHELIA_CLIENT_ID` | `meowgram` | Public client identifier registered in Authelia. This repository now uses the canonical ID; align the Authelia registration in `purrbrews-containers` before deploying. |
| `AUTHELIA_JWKS_URL` | *(Derived)* | Authelia cryptographic public keys URL. |
| `AUTHELIA_DISCOVERY_URL` | *(Derived)* | OpenID configuration discovery endpoint URL. |
| `AUTHELIA_AUTHORIZATION_ENDPOINT` | *(Derived)* | OIDC PKCE authorization endpoint. |
| `AUTHELIA_TOKEN_ENDPOINT` | *(Derived)* | OIDC token exchange endpoint. |
| `AUTHELIA_USERINFO_ENDPOINT` | *(Derived)* | OIDC userinfo endpoint. |
| `AUTHELIA_REVOCATION_ENDPOINT` | *(Derived)* | OIDC token revocation endpoint. |
| `AUTH_REDIRECT_URI` | *(Dynamic)* | OAuth redirect URI (default: RFC 8252 loopback on desktop, origin on web). |

---

## 9. Operations & Developer Playbook

### 9.1 Starting the Infrastructure (PostgreSQL + Go Backend)

```powershell
cd C:\path\to\meowGram

# 1. Initialize environment files if not present (then set a real POSTGRES_PASSWORD)
if (!(Test-Path .env)) { Copy-Item .env.example .env }
if (!(Test-Path deploy/.env)) { Copy-Item deploy/.env.example deploy/.env }

# 2. Build and launch services in detached mode (same invocation as roastery, per AGENTS.md §3)
docker compose --env-file .env --env-file deploy/.env -f deploy/docker-compose.yml up -d --build

# 3. Verify health status
curl http://localhost:8080/healthz
```

> [!NOTE]
> ✅ **Fixed in 1.0.1**: compose now **requires** `POSTGRES_PASSWORD` (it refuses to start without it) and binds both published ports to `127.0.0.1` by default. Set `POSTGRES_PASSWORD` in `deploy/.env` before the first `up`.

### 9.2 Launching the Flutter Client with OIDC PKCE

#### On Google Chrome (Web):
```powershell
cd C:\path\to\meowGram\client

flutter run -d chrome `
  --dart-define=APP_DOMAIN=localhost `
  --dart-define=HTTP_PORT=8080 `
  --dart-define=AUTHELIA_CLIENT_ID=meowgram `
  --dart-define=AUTHELIA_ISSUER_URL=http://localhost:9091 `
  --dart-define=APP_ENV=development
```

#### On Windows Desktop:
```powershell
flutter run -d windows `
  --dart-define=APP_DOMAIN=localhost `
  --dart-define=HTTP_PORT=8080 `
  --dart-define=AUTHELIA_CLIENT_ID=meowgram `
  --dart-define=AUTHELIA_ISSUER_URL=http://localhost:9091 `
  --dart-define=APP_ENV=development
```

### 9.3 Automated Testing

```powershell
# Run Flutter client unit and widget test suite
cd C:\path\to\meowGram\client
flutter test

# Run Go backend test suite (prefer -race: the hub is concurrency-heavy)
cd C:\path\to\meowGram\server
go test -race ./...
```

**⚠ Correction**: Go tests cover `auth` (verifier with a mock key set), `chat` (hub lifecycle), `config` and `handler` (sync parsing and validation). There are **no** tests for migrations, repositories, `ReadPump`/`WritePump`, the auth middleware or CORS. As of 2026-10-07 on `feat/push-notifications`, the `chat` package **does not compile** (`hub_test.go` calls `NewHub(logger)`; the signature is now `NewHub(logger, fcmService)`). ✅ **Fixed in 1.0.1**: the suite compiles and passes under `-race`, with new tests for hub safety (closed-channel panic, shutdown, content-free push), mandatory OIDC claims, strict audience and timestamp parsing. Client: 53 tests, including `release_regression_test.dart`.

---

## 10. Release 1 Build & Packaging Procedures

### 10.1 Production Environment Target
All production binaries must be compiled with `--dart-define` flags targeting the production infrastructure. Keep the real values in a **gitignored** `--dart-define-from-file` (AGENTS.md known gap: `client/config/production.json` and `build_all.*` defaults currently hardcode real domains and are tracked). The deployment on roastery is `meow.<domain>`, not `meowgram.<domain>` as the old defaults assumed.
```bash
--dart-define=APP_ENV=production \
--dart-define=APP_DOMAIN=meow.example.home.arpa \
--dart-define=HTTP_PORT=443 \
--dart-define=USE_SECURE_SCHEMES=true \
--dart-define=AUTHELIA_ISSUER_URL=https://auth.example.home.arpa \
--dart-define=AUTHELIA_CLIENT_ID=meowgram \
--dart-define=API_BASE_URL=https://meow.example.home.arpa \
--dart-define=WS_BASE_URL=wss://meow.example.home.arpa/ws
```

### 10.2 Automated Build Execution Scripts
Run the automated build script for sequential compilation:
- **On Windows (PowerShell)**:
  ```powershell
  deploy/scripts/build_all.ps1 -Target all
  ```
- **On Linux / macOS (Bash / CI/CD)**:
  ```bash
  chmod +x deploy/scripts/build_all.sh
  ./deploy/scripts/build_all.sh all
  ```

### 10.3 Android Signing & Keystore Generation
To publish to Google Play or generate official release APKs:
1. **Generate Local Keystore** (execute once on local secure machine):
   ```bash
   keytool -genkey -v -keystore upload-keystore.jks -storetype JKS -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
2. **Configure `android/key.properties`**:
   Copy `android/key.properties.example` to `android/key.properties` and fill in:
   ```properties
   storePassword=your_keystore_password
   keyPassword=your_key_password
   keyAlias=upload
   storeFile=../upload-keystore.jks
   ```
   > [!CAUTION]
   > NEVER commit `upload-keystore.jks` or `key.properties` to version control. Both patterns are enforced in `.gitignore`.
3. **Build Artifacts**:
   - Google Play Bundle: `flutter build appbundle --release` &rarr; `build/app/outputs/bundle/release/app-release.aab`
   - Direct Install APK: `flutter build apk --release` &rarr; `build/app/outputs/flutter-apk/app-release.apk`

### 10.4 iOS & macOS Code Signing Procedures (Manual Xcode Steps)
Apple platforms enforce cryptographic code signing and provisioning profiles that **cannot be fully automated via command-line scripts without an active Apple Developer Team**:
1. **Open Workspace**:
   - iOS: Open `client/ios/Runner.xcworkspace` in Xcode.
   - macOS: Open `client/macos/Runner.xcworkspace` in Xcode.
2. **Signing & Capabilities**:
   - Select the `Runner` target.
   - Under the `Signing & Capabilities` tab, select your team (`Team: PurrBrews LLC`).
   - Bundle Identifier is locked to `com.purrbrews.meowgram`.
   - Check `Automatically manage signing` (recommended) or import manual Distribution Provisioning Profiles.
3. **App Sandbox & Hardened Runtime (macOS)**:
   - Verify `Incoming Connections (Server)` and `Outgoing Connections (Client)` are checked to permit WebSocket/HTTP connectivity and the 8088 loopback login listener.
   - **⚠ Correction**: there is no `Runner.entitlements`. The files are `DebugProfile.entitlements` (has `network.server`, **missing `network.client`**) and `Release.entitlements` (**missing both**). As committed, a sandboxed macOS build cannot reach the backend or Authelia, and the release build cannot bind the login listener. `flutter_secure_storage` on macOS may also need a Keychain Sharing (`keychain-access-groups`) entitlement. ✅ **Fixed in 1.0.1**: `network.client` is added to both files and `network.server` to Release. The Keychain question still needs verifying on a Mac.
4. **Archive & Distribution**:
   - In Xcode menu, select `Product > Archive`.
   - In the Organizer window, click `Distribute App` &rarr; `App Store Connect` (or `Direct Distribution / Developer ID` for notarized macOS `.dmg`).

#### 10.4.1 Day 1 iOS Testing: Progressive Web App (PWA) Mode
> [!WARNING]
> The review-hardening branch adds a Flutter web image to Compose. A deployment must rebuild and start it before the root URL is served. Local bind is `127.0.0.1:8081`; the optional development Traefik routes `/` to the frontend and `/api`, `/ws`, and `/healthz` to the backend.

To test on iOS devices without waiting for Apple Developer Team certificate provisioning:
1. Navigate to `https://meow.example.home.arpa` in Safari on iOS.
2. Tap the Share button &rarr; **Add to Home Screen**.
3. Launch **meowGram** from the Home Screen. The app runs in standalone fullscreen (`apple-mobile-web-app-capable: yes`, `default` status bar since §19) with CanvasKit and core assets cached by `sw.js` for instant subsequent cold starts.

#### 10.4.2 iOS Custom URL Scheme & Mobile Deep Link Interception
For native mobile (iOS & Android) UAT and Authelia OIDC callback interception:
1. **Custom URL Scheme Registration (`CFBundleURLTypes`)**:
   - `client/ios/Runner/Info.plist` registers the custom URL scheme `meowgram`:
     ```xml
     <key>CFBundleURLTypes</key>
     <array>
       <dict>
         <key>CFBundleTypeRole</key>
         <string>Editor</string>
         <key>CFBundleURLSchemes</key>
         <array>
           <string>meowgram</string>
         </array>
       </dict>
     </array>
     ```
   - `client/android/app/src/main/AndroidManifest.xml` configures the matching `VIEW` intent-filter with `android:scheme="meowgram"` and `android:host="callback"`.
2. **Mobile Deep Link Interception (`app_links` & `OidcPlatformIoHelper`)**:
   - On mobile (`Platform.isIOS || Platform.isAndroid`), `OidcPlatformIoHelper` subscribes to `AppLinks().uriLinkStream` and inspects `getLatestLink()` / `getInitialLink()` instead of attempting to bind a loopback HTTP server.
   - Deep links matching `meowgram://` validate `state == expectedState` for CSRF protection and ignore stale links from prior sessions.
   - Extracts the authorization `code` and hands off to `AuthController` for PKCE token exchange.
3. **Cross-Platform Discrepancies & Background Survival**:
   - **Browser Launch Mode**: `AuthController` uses `LaunchMode.externalApplication` to open the system browser (Safari on iOS, Chrome on Android) outside of an embedded webview, allowing clean session isolation and automatic callback bounce.
   - **Background Survival**: `AuthController` retains `_pendingPkce` and `_pendingRedirectUri` on the controller instance, preventing state loss during OS app suspension while Safari is in the foreground. This is in-memory only: if the OS *terminates* the app while the browser is open, the verifier is lost and the login must be restarted.
   - **Custom scheme caveat**: `meowgram://` can be claimed by any app on Android. PKCE protects the code exchange, but an App Link or Universal Link is the stronger option (AGENTS.md known gap).
   - **Persistent Token Storage**: Tokens are immediately persisted to secure native storage (`flutter_secure_storage` with Keychain `first_unlock` accessibility on iOS/macOS and EncryptedSharedPreferences on Android) upon PKCE token exchange, prior to routing to `/chat`. Rehydration occurs on app cold start and when returning to the foreground (`AppLifecycleState.resumed`).
   - **Redirect URI Auto-Resolution**: `AppConfig.authRedirectUri` automatically resolves to `meowgram://callback` on iOS/Android, and `http://127.0.0.1:8088/callback` on Desktop.
4. **Physical Device Launch Script (`deploy/scripts/run_ios_physical.sh`)**:
   - Launches meowGram on a connected iOS device using `--dart-define-from-file`.
   - Supports `--clean` / `-c` (or `CLEAN=true`) to invalidate Flutter and Xcode build caches (`flutter clean && flutter pub get`), forcing Xcode to re-index the updated `Info.plist`.
   - Usage:
     ```bash
     # Launch in production release mode with clean cache
     ./deploy/scripts/run_ios_physical.sh production release --clean

     # Launch on specific device ID
     ./deploy/scripts/run_ios_physical.sh production release --clean -d <DEVICE_ID>
     ```
5. **Deep Link Verification**:
   - **Simulator**: `xcrun simctl openurl booted "meowgram://callback?code=mock_code&state=mock_state"`
   - **Physical Device**: Open Safari and navigate to `meowgram://callback?code=test&state=test_state`. Safari prompts to open "meowGram", confirming native scheme registration and deep link routing.

#### 10.4.3 Post-Login UAT Hardening & Release 1 Fixes
During Release 1 iOS UAT, four post-login blockers were identified and resolved:
1. **WebSocket Handshake Validation (RS256 & Claim Normalization)**:
   - *Problem*: Authelia signs JWTs with RS256 and often includes trailing slashes in the issuer (`https://auth.domain/`), causing strict string match verification to fail with HTTP 401 during the WebSocket upgrade handshake. Additionally, audience (`aud`) claims were rejected if not strictly matched.
   - *Fix*: The Go backend `OIDCVerifier` leverages `keySet.VerifySignature(ctx, rawToken)` against Authelia's JWKS for cryptographic integrity, followed by explicit normalized claim validation (`validateIssuer` with trailing-slash tolerance, `validateAudience` accepting client ID, audience, or backend domain, and 1-minute expiration clock skew).
   - **⚠ Correction**: the fix over-corrected. `validateAudience` accepts tokens with **no `aud`** (unless `AUTHELIA_AUDIENCE` is set) and always accepts the hardcoded strings `meowgram` and `meowgram-client`; `exp` is only checked *if present*. See §12, H3. ✅ **Fixed in 1.0.1**.
2. **App Backgrounding & Session Persistence**:
   - *Problem*: Backgrounding the app on iOS cleared transient in-memory state or prompted route guards to redirect back to `/login`.
   - *Fix*: Integrated `flutter_secure_storage` via `TokenStorage`. Tokens are written immediately after PKCE exchange completion, before navigation to `/chat`. `MeowGramApp` observes `WidgetsBindingObserver.didChangeAppLifecycleState` to trigger `authController.checkSession()` when resuming foreground activity.
3. **Friendly Username Resolution**:
   - *Problem*: Authelia access tokens use raw UUIDs in the `sub` claim (e.g. `@141a5dfa...`), which rendered directly in the UI instead of the user's nickname.
   - *Fix*: `UserProfile.fromTokens()` and `fromJwt()` decode access token payload claims hierarchically: `preferred_username` -> `name` -> `email prefix` -> `sub`, providing human-friendly chat identities.
4. **Elimination of Hardcoded Presence Data**:
   - *Problem*: The drawer presence roster showed static mock cats (Mittens, Felix, Garfield, Luna).
   - *Fix*: The Go `Hub` broadcasts dynamic `presence` frames (`type: "presence"`, `users: []UserPresence`) whenever clients connect or disconnect. `ChatBloc` tracks `activeUsers` in state, and `Sidebar` renders live member counts, loading states, and active users.
5. **Traefik Path-Based Routing & Ingress Separation**:
   - *Problem*: In deployments where the Flutter frontend PWA and Go backend share the same domain (e.g. `meow.example.home.arpa`), Traefik's default host routing routed all traffic to the frontend container, silently dropping WebSocket handshake (`/ws`) and API requests.
   - *Fix*: Updated `meowgram-server` Traefik router labels in `deploy/docker-compose.yml` with rule `Host(\`${APP_DOMAIN:-localhost}\`) && (PathPrefix(\`/ws\`) || PathPrefix(\`/api\`) || PathPrefix(\`/healthz\`))` and priority `100`, guaranteeing backend endpoints take precedence over the frontend catch-all router.

### 10.5 Windows Packaging & Signing
1. Binary outputs compile to `build/windows/x64/runner/Release/meowGram.exe`.
2. **Metadata Configuration**: `client/windows/runner/Runner.rc` is configured with the target metadata (`CompanyName: com.purrbrews`, `ProductName: meowGram`, `FileDescription: meowGram`).
3. Sign with Authenticode EV certificate via `signtool.exe`:
   ```cmd
   signtool sign /tr http://timestamp.digicert.com /td sha256 /fd sha256 /a "build\windows\x64\runner\Release\meowGram.exe"
   ```

### 10.6 Backend Docker Image Rollout

**⚠ Correction**: the previous registry-push procedure conflicted with AGENTS.md ("Git-only deployment on Docker: what runs is built from this repo through `deploy/docker-compose.yml`"). It also targeted a compose service named `backend`, which doesn't exist; the service is `server`, and its image is `meowgram-server:latest`. The supported rollout is:

1. **On the host (roastery), update the checkout**:
   ```bash
   git fetch origin && git switch main && git pull --ff-only
   ```
2. **Rebuild and restart the server only**:
   ```bash
   docker compose --env-file .env --env-file deploy/.env -f deploy/docker-compose.yml up -d --build --no-deps server
   ```
3. **Health Check Verification**:
   ```bash
   curl -f https://meow.example.home.arpa/healthz
   ```

`deploy/scripts/build_all.*` still tags `meowgram:1.0.0`, which is useful for local verification but not what compose runs. Migrations run automatically at server start, so take a database backup first: there are **no backups** on roastery yet (AGENTS.md known gap).

### 10.7 FCM Push Notification Architecture

> [!NOTE]
> PR #15 (`feat/push-notifications`) was merged on 2026-10-07 and hardened in release 1.0.1: content-free pushes, subscribe only while signed in, credentials mounted via compose. See §12.9.

During the transition from Apple Push Notifications (APN) direct integration to Firebase Cloud Messaging (FCM), several key decisions were made:
- **FCM Over APN**: We chose FCM because it abstracts away Apple's strict background notification constraints and unifies our push notification code across Android, iOS, and Web platforms using a single publisher.
- **Go Backend Publisher**: The Go backend utilizes the `firebase.google.com/go/v4/messaging` SDK. The Hub uses a separate goroutine to publish to the `room_lounge` topic whenever a message of type `chat` is broadcasted, ensuring no blocking of the main WebSocket fan-out loop.
- **Zero Hardcoding Compliance**: The Go server reads `GOOGLE_APPLICATION_CREDENTIALS` for the Service Account JSON.
  - **⚠ Correction**: the file is *not* covered by `.gitignore`, which only ignores `*.pem`, `*.key`, `*.cert` and `*.crt`. Add an explicit pattern (e.g. `*service-account*.json`, `deploy/secrets/`) before the file ever enters the tree. ✅ **Fixed in 1.0.1**.
  - **⚠ Correction**: `deploy/docker-compose.yml` neither passes the variable nor mounts the file, so push is silently disabled in every Docker deployment. ✅ **Fixed in 1.0.1**: compose mounts `deploy/secrets/` read-only at `/run/secrets` and passes `GOOGLE_APPLICATION_CREDENTIALS` (see `deploy/secrets/README.md`).
- **Flutter Client Configuration**: The client employs `flutterfire_cli` to auto-generate `firebase_options.dart`, meaning API Keys are embedded publicly but do not compromise the backend's secret Service Account key. The client calls `FirebaseMessaging.instance.subscribeToTopic('room_lounge')` to receive messages, handling them in both foreground and background states.
- **⚠ Privacy design flaw (release-blocking)**:
  - The client subscribes to `room_lounge` in `main.dart` **before login** and never unsubscribes on logout.
  - The server puts the **full message text** in the notification body.
  - FCM topics have no access control, so any install of the app, logged in or not (e.g. a sideloaded APK), receives every lounge message. This bypasses Authelia entirely and sends household chat content through Google.
  - Fix: register per-device FCM tokens through an authenticated endpoint and send **data-only** "new message" pings with no text; the app then fetches over the authenticated API. Interim minimum: subscribe after login, unsubscribe on logout, drop the body.
  - ✅ **Fixed in 1.0.1** (interim): pushes are content-free ("New messages in the lounge 🐾"), with no text and no sender; they collapse per topic and are throttled to one per 30 s. Devices subscribe only while signed in, unsubscribe on logout, and old pre-login subscriptions are removed. **Still open:** an unauthenticated install can still learn *that* the lounge is active. Per-device tokens remain the proper fix.
- **Other FCM gaps**:
  - Senders receive pushes for their own messages, and pushes are sent even when every user is online.
  - FCM rejects payloads over 4 KB, while the WebSocket accepts up to 512 KB.
  - `created_at` is sent via `time.Time.String()`, not RFC 3339.
  - `requestPermission()` and `subscribeToTopic()` are awaited before `runApp`, so the OS permission prompt and any offline stall block the first frame.
  - `firebase_messaging` has no Windows support; the web build has no `firebase-messaging-sw.js` or VAPID key.
- **Pending Apple Notifications Setup**: 
  - **Backend**: `server/internal/fcm/service.go` currently lacks the `APNSConfig` payload. This needs to be added for iOS devices to play sounds and update badge counts.
  - **Xcode**: The `aps-environment` entitlement must be added via Xcode (Signing & Capabilities -> Push Notifications).
  - **Apple Developer Portal**: An APNs Auth Key (.p8) needs to be generated and uploaded to the Firebase Console for production use.

### 10.8 JSON Configuration for Build Environments
To clean up lengthy `--dart-define` build commands, we migrated to using `--dart-define-from-file=config/production.json`.
- **`client/config/production.json`**: Centralizes production URLs and ports. Passed to the Flutter CLI during compilation. **⚠ Correction**: this file is tracked and contains real domains (and the `meowgram-client` client ID), which violates AGENTS.md. Move it to a gitignored `config/production.local.json` and keep a placeholder-only template under version control. ✅ **Fixed in 1.0.1**: the scripts prefer `config/<env>.local.json` and refuse release builds that would use placeholder domains.
- **Testability**: `client/test/production_config_test.dart` ensures the `AppConfig` properly reads and cascades these configuration values.

### 10.9 ADR: Push Notifications — FCM vs. APNs

*Added in PR #19 (`docs/adr-updates`); renumbered from §12 and annotated in 1.0.1.*

#### Context
meowGram is a real-time chat application requiring instant message delivery across all supported platforms (Web, Android, iOS, macOS, Windows). Initially, a background sync approach via `workmanager` combined with `flutter_local_notifications` was explored to simulate push notifications on mobile.

#### Problem
Apple imposes strict restrictions on background execution on iOS:
1. `BGAppRefreshTask` (used by `workmanager`) is scheduled based on proprietary OS heuristics (battery life, user habits) and does not guarantee execution intervals.
2. If an app is force-quit, iOS suspends background execution entirely.
3. Apple's App Store Guidelines prohibit using background execution purely to poll for notifications.
To achieve real-time alerts, Apple mandates the use of Remote Push Notifications.

#### Options Considered

**1. Firebase Cloud Messaging (FCM).** FCM provides a unified cross-platform push infrastructure. For iOS, it wraps APNs under the hood. For Android, it uses Google Play Services natively.
- Pros: unified Go backend API (one payload format); built-in "Topics" (e.g. subscribing to a chat room), removing the need for device-token fan-out logic in Go; mature Flutter integration (`firebase_messaging`).
- Cons: adds a Google dependency and requires Firebase configuration (`google-services.json`, `GoogleService-Info.plist`).

**2. Direct APNs.** The Go backend integrates directly with Apple's servers using p8 certificates.
- Pros: eliminates Google as a middleman for Apple devices, maximizing privacy.
- Cons: Android natively requires FCM, so the backend would maintain **both** FCM and APNs; requires device types in PostgreSQL and manual routing (no Topics).

#### Decision
**Firebase Cloud Messaging (FCM)** was selected. Maintaining dual push implementations outweighed the privacy benefit of bypassing Google for iOS, given that Android needs FCM anyway.

#### Consequences (added in 1.0.1)
- **Topics have no access control**: any install of the app can subscribe to `room_lounge`, signed in or not. Therefore the payload must never carry message text or sender identity. 1.0.1 sends a content-free, collapsed "New messages in the lounge" notice.
- The "no device-token fan-out" advantage is exactly what causes the exposure. The planned follow-up is per-device tokens registered through an authenticated endpoint, with data-only pings, so only signed-in devices are notified.
- Windows (no FCM plugin) relies on the live WebSocket while the app runs. Web push without FCM, signed with the server's own VAPID key, came in 3.1 for browsers and Home Screen apps: see the [Web Push contract](docs/releases/release-3/web-push-contract.md).

### 10.10 Brand Assets & Launcher Icons

The logo is a white cat-head speech bubble on a violet (`#8B6CF0` → `#5236A8`)
rounded square, matching the app's `#6750A4` seed colour. The SVGs in `brand/`
are the source of truth; every raster file is generated from them.

| Source (`brand/`) | Generated file | Used for |
|---|---|---|
| `meowgram-logo.svg` | (none) | Project logo with wordmark, shown in the README; adapts to dark mode |
| `meowgram-icon.svg` | `client/assets/brand/logo.png` (512 px) | In-app logo (`MeowGramLogo`): login screen, sidebar/drawer header |
| | `client/assets/icon/icon_rounded.png` | Windows `.ico`, macOS app icon |
| | `client/android/.../drawable-xxhdpi/launch_logo.png` | Android launch splash (`launch_background.xml`) |
| | `client/ios/.../LaunchImage.imageset/*` | iOS launch screen |
| `meowgram-icon-full-bleed.svg` | `client/assets/icon/icon.png` | iOS app icon (iOS masks the corners), Android legacy icon, web favicon/PWA icons |
| `meowgram-icon-foreground.svg` | `client/assets/icon/icon_foreground.png` | Android adaptive icon foreground (background `#6A4FCB`) |
| `meowgram-icon-monochrome.svg` | `client/assets/icon/icon_monochrome.png` | Android 13+ themed icon |
| (same silhouette path) | `res/drawable/ic_stat_meowgram.xml` | Android status-bar notification icon, kept from resource shrinking by `res/raw/keep.xml` |

The web shell (`client/web/index.html`) shows the PWA icon as a splash until
Flutter fires `flutter-first-frame`.

It also keeps `viewport-fit=cover` on the viewport tag (script
`keep-viewport-fit`). Flutter 3.44 replaces the page's viewport tag at start-up
with its own, which has no `viewport-fit`. In the iPhone Home Screen app that
switched the layout away from the full screen under the black-translucent
status bar, so taps landed below the finger, and it zeroed the
`env(safe-area-inset-*)` values that `device_insets_web.dart` reads. Flutter
3.50 keeps `viewport-fit` itself (flutter/flutter#84833): remove the script, and
its test `web_viewport_fit_test.dart`, when the client moves to 3.50.

To change the logo, edit the SVGs and then regenerate (Docker only):

```bash
sh brand/render.sh
```
```bash
cd client && dart run flutter_launcher_icons
```

`flutter_launcher_icons` rewrites a few unrelated files (Xcode project, plugin
registrants, `manifest.json`), and those changes are usually only line endings.
Revert them unless their content actually changed. The status-bar icon's
`pathData` is copied from `meowgram-icon-monochrome.svg`, so update it by hand
if the silhouette changes.

### 10.11 Published Packages & Runtime Server Configuration

Published packages contain **no domain**, so the public repository can ship them
(AGENTS.md: no real domain in tracked files). Each client learns its server at
runtime.

**`GET /api/client-config`** (server, public, no authentication; the path is fixed
because a client calls it before it knows anything else). It returns the
sign-in settings the server already has: `issuer` (`AUTHELIA_ISSUER`),
`client_id` (`AUTHELIA_CLIENT_ID`) and the endpoint paths (`ws_path`,
`ws_ticket_path`, `sync_path`, `push_devices_path`, `health_path`). Nothing in it
is secret: the issuer and the public client ID appear in every login redirect.
No new environment variable.

**How each client finds its server:**

| Build | Server |
|---|---|
| Web, published image | Its own origin. The web app and `/api` + `/ws` must share an origin, which the Traefik routes in `deploy/docker-compose.yml` already do |
| Android, iOS, Windows, macOS, published | Asks for the server address on first launch (`ServerSetupScreen`), reads `/api/client-config`, stores the result next to the tokens. **Change server** on the sign-in screen logs out (clearing the cached messages) and asks again |
| Any build with `APP_DOMAIN` or `API_BASE_URL` defined | Compiled in, as before (development, `build_all.*`, the compose web image) |

- Offline-first still holds: the stored server is applied before the first
  frame, and re-checked against `/api/client-config` in the background.
- Plain `http://` is accepted only for `localhost` / `127.0.0.1`; a remote server
  and its issuer must be `https://`.
- The background sync isolate reads the stored server and does nothing until
  there is one, so a token is never sent to a default host.
- The Dockerfile's web build compiles in only the build arguments that are set.
  Compose still passes them, so the self-built web image is pinned to its
  domain exactly as before.

**Release workflow** (`.github/workflows/release.yml`):

| Trigger | Result |
|---|---|
| Tag `vX.Y.Z` (must equal `version:` in `client/pubspec.yaml`) | Scratch verification, then: `ghcr.io/purrmonster/meowgram-server` and `meowgram-web` (`linux/amd64` + `linux/arm64`, tags `X.Y.Z` and `latest`) pushed to GHCR; `meowGram-X.Y.Z.apk`, `meowGram-X.Y.Z-setup.exe` (Windows installer), `meowGram-X.Y.Z-unsigned.dmg`, `meowGram-X.Y.Z-unsigned.ipa` and `SHA256SUMS.txt` attached to a **draft** GitHub Release, with install notes, for the owner to review and publish |
| Pull request changing `release.yml`, `client/pubspec.yaml` or `client/windows/installer/` | Builds every package as workflow artifacts; publishes nothing. A version bump is therefore fully built before its tag |
| Manual run (Actions → Release packages → Run workflow; needs the workflow on `main`) | Same: builds everything, publishes nothing |

Owner prerequisites (credentials stay with the owner, AGENTS.md §1.5):

- **Android release key.** A tag build fails without one rather than publish a
  debug-signed APK. Generate the keystore on your own machine (§10.3), then add
  the repository secrets `ANDROID_KEYSTORE_BASE64` (the `.jks` file, base64),
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`.
  Keep the keystore backed up: updates must be signed with the same key.
- **Apple builds are unsigned** (decision 2026-10-12: no paid Apple developer
  account). The `.dmg`'s app is ad-hoc signed: first launch needs System
  Settings → Privacy & Security → Open Anyway. The iOS `.ipa` has to be
  re-signed with a free Apple ID (AltStore or Sideloadly; renewed every 7 days)
  before it installs. Not yet tried on a Mac: whether `flutter_secure_storage`
  can use the keychain from an ad-hoc-signed, sandboxed build; if sign-in
  doesn't persist on macOS, start there.
- **Windows installer** (`client/windows/installer/meowgram.iss`, Inno Setup):
  per-user install with a Start-menu shortcut and an uninstaller, the Visual C++
  runtime bundled next to the exe. Its `AppId` must never change (upgrades find
  the installed copy by it). Not code-signed, so SmartScreen warns on first run.
- **Push notifications** in published apps use this repo's Firebase project
  (`google-services.json`, `firebase_options.dart`); a server delivers them only
  with that project's service account. Other servers simply run without push.
- **GHCR visibility.** Check the two packages under the account's Packages tab
  after the first tag; set them public if others should pull them.

To release: bump `version:` in `client/pubspec.yaml` on a branch, merge it, then
tag `main`:

```bash
git tag v1.1.0 && git push origin v1.1.0
```

Never move or re-push a published tag. If only the final `release` job fails
(the packages and images built), create the draft from that run instead:
`gh run download <run> -n package-android -n package-windows -n package-apple`,
`sha256sum -- meowGram-* > SHA256SUMS.txt`, then
`gh release create vX.Y.Z --draft --verify-tag --generate-notes meowGram-* SHA256SUMS.txt`
with the install notes from the workflow. That is how v1.1.0 was released
(2026-10-13): the job had tried to download the image build-record artifacts,
which it now skips (`package-*` only).

---

## 11. Review Gate & Verification Checklist

> Re-verified 2026-10-07 against branch `feat/push-notifications` (§12). Items that were ticked but don't hold have been unticked, with the reason.

- [x] Database migration `000002_create_messages_table.up.sql` created and verified.
- [x] Foreign key constraint properly mapped to `users.authelia_sub`.
- [x] In-memory Go `Hub` maintains thread-safe registry of connected clients via goroutines and channels. *(`Hub.ClientCount()` reads the map from outside the hub goroutine; it's unused in production but unsafe.)*
- [x] Separate `ReadPump` and `WritePump` goroutines guarantee Gorilla WebSocket concurrency safety. *(Exception: `ReadPump` writes error notices to `client.send` directly, which can panic after eviction; §12, M9.)*
- [x] Strict **Persistence Before Broadcast**: Inbound messages are inserted into PostgreSQL before dispatching to `hub.Broadcast`.
- [x] WebSocket handler authenticates connections via OIDC token and sends last 50 historical messages upon connection.
- [x] Unit test suite (`hub_test.go`, `hub_safety_test.go`) validates Hub lifecycle, registration, unregistration, broadcasting, eviction safety, shutdown and push payloads. (Was broken by `a709637`; fixed in 1.0.1.)
- [x] `ChatMessage` model with JSON wire protocol parsing, time formatting (`intl`), and `isFromSelf` matching.
- [x] `ChatBloc` state management with `flutter_bloc` managing message list, deduplication, and chronological sorting. *(`ChatState ==` compares lengths only; §12, M12.)*
- [x] `MessageBubble` dynamically styled (right-aligned primary for self, left-aligned for peers with `@username`, centered pills for system events).
- [x] `ChatInputBar` responsive keyboard handling with `SafeArea` and `MediaQuery.viewInsetsOf`.
- [x] Timeline auto-scrolling with `ScrollController` on message receipt and submission.
- [x] `ResponsiveLayout` responsive wrapper with 800.0 logical pixel breakpoint distinguishing desktop dual-pane from mobile drawer.
- [x] `Sidebar` desktop navigation widget displaying the lounge, active online members, and user profile footer (1.0.1: mock rooms and fake unread counts removed).
- [x] `HiveLocalMessageRepository` cross-platform offline message cache using `hive_flutter` with fallback in-memory repository.
- [x] Cache-to-live handoff in `ChatBloc` delivering instant offline launch before live WebSocket hydration. (1.0.1: nothing network-bound before `runApp`; offline refresh failures keep the session.)
- [x] Version string bumped to `1.0.0+1` in `client/pubspec.yaml`.
- [x] Application uniformly named "meowGram" across Android, iOS, macOS, Windows, and Web.
- [x] Launcher icons generated across all OS platforms using `flutter_launcher_icons`.
- [x] Automated build scripts created: `deploy/scripts/build_all.ps1` and `deploy/scripts/build_all.sh`.
- [x] Production `--dart-define` parameters with secure schemes, sourced from the gitignored `config/production.local.json` (tracked `production.json` = placeholders).
- [x] Android release signing configured with `key.properties` and keystore documentation provided.
- [x] Backend Docker image builds (`go build ./...` verified 2026-10-07; image size not re-measured).
- [x] Manual Xcode code signing steps documented for iOS/macOS App Store and TestFlight distribution.
- [x] Full client test suite passing: **53/53** (`flutter test`, Flutter 3.47.6, release 1.0.1). `flutter analyze`: **no issues**. `flutter build web --release`: succeeds (wasm dry run OK).
- [x] Go backend test suite passing under `go test -race -count=3 ./...`; `go vet` and `gofmt` clean.
- [x] Production Web build compiled successfully to `client/build/web`.
- [ ] Web client usable end-to-end. *Web OIDC login fixed in 1.0.1; the web bundle is still not served by any container (404).*
- [x] Go backend `OIDCVerifier` enforces signature, issuer, **mandatory audience and expiry** (1.0.1).
- [x] Token storage persisted via `flutter_secure_storage` immediately upon PKCE exchange; rehydrated on startup and app foregrounding (`AppLifecycleState.resumed`).
- [x] Authelia user profile extraction resolves `preferred_username` -> `name` -> `email prefix` -> `sub` to avoid raw UUID display in UI.
- [x] Mock presence data removed from `Sidebar`; Go `Hub` presence frame (`type: "presence"`) drives dynamic active roster in `ChatBloc`.
- [x] Traefik router labels in `deploy/docker-compose.yml` updated with path prefixes (`/ws`, `/api`, `/healthz`) and priority 100 to prevent shared-domain collision with frontend container.
- [x] macOS sandbox entitlements allow outgoing and incoming network (1.0.1; verify on a Mac).
- [x] Push notifications do not leak message content or sender to unauthenticated installs (1.0.1 content-free payload; activity itself is still visible to any subscriber until per-device tokens land).
- [x] Compose binds published ports to `127.0.0.1` and requires `POSTGRES_PASSWORD` (1.0.1).
- [ ] Database backups exist for roastery (AGENTS.md known gap).

---

## 12. Analysis by Claude (2026-10-07)

> Independent code review of the whole monorepo (server, client, deploy, docs), performed on branch `feat/push-notifications` at `417e30d` (= `main` at `7fd1b19` + PR #15) and re-checked against `origin/main` at `0162395`. The only change on `main` since then (`7267bdd`: OIDC errors propagated to the UI, login timeout 180 s → 600 s) does not affect these findings. Findings marked **verified** were reproduced by running code; the rest come from reading the source. **H1 and H2 exist only on the `feat/push-notifications` branch**; everything else applies to `main`. Line numbers refer to `417e30d` and may be off by a few lines on `main`.

### 12.1 Method & verification results

| Check | Environment | Result |
|---|---|---|
| `go build ./...` | Go 1.27.1 (toolchain per `go.mod`), Linux | ✅ builds |
| `go vet ./...` | same | ❌ `internal/chat/hub_test.go:15`: not enough arguments in call to `NewHub` |
| `go test -race -count=1 ./...` | same | ❌ `chat` [build failed]; ✅ `auth`, `config`, `handler`. With the one-line test fix, `chat` passes and **no data races** were reported. |
| `gofmt -l .` | same | 16 files flagged, all due to CRLF line endings (no `.gitattributes`) |
| `flutter test` | Flutter 3.47.6 stable, Windows | ✅ 40/40 |
| `flutter analyze` | same | 45 info-level (mostly `withOpacity` → `withValues` deprecations and unnecessary imports), 0 warnings or errors |
| Secrets in git | `git ls-files` | ✅ no `.env`, keystore or `key.properties` tracked; only public Firebase config |
| Probe: token with no `exp` and no `aud` | ad-hoc Go test against `OIDCVerifier` | ❌ **accepted** |
| Probe: `aud=meowgram-client` with strict `AUTHELIA_AUDIENCE` set | same | ❌ **accepted** |
| Probe: `ParseSyncTimestamp("2026-10-03 13:40:00")` | ad-hoc Go test | ❌ rejected (dead layout) |

### 12.2 What is solid

- **Persistence before broadcast** is implemented as specified: `ReadPump` inserts, then sends to `hub.Broadcast`, and a failed insert means nothing is broadcast.
- **Single reader and single writer per connection**, with write deadlines and pings in `WritePump` and read deadlines and a pong handler in `ReadPump`.
- **Non-blocking fan-out with eviction** at 256 frames.
- **PKCE** is correct: S256, a 64-character verifier from `Random.secure()`, and state checked on desktop and mobile. The app holds no client secret.
- **Tokens** live in `flutter_secure_storage`; nothing sensitive is logged server-side (the request logger records the path only, never the query string).
- **Container** is multi-stage, non-root (uid 10001) and static, with migrations embedded and a healthcheck.
- The client test suite is broad: sync, layout, UAT regressions and deep links.

### 12.3 Findings

Severity: **High** = security/privacy exposure, data loss, or a platform that doesn't work. **Medium** = correctness or robustness bug with real user impact. **Low** = hygiene.

#### High

| ID | Finding | Where | Fix direction |
|---|---|---|---|
| **H1** | Go test suite broken on the current branch, against AGENTS.md workflow rule 3 (verified). | `server/internal/chat/hub_test.go:15` | `NewHub(logger, nil)`; run `go test -race ./...` before every PR. |
| **H2** | Push notifications leak all chat content outside Authelia: topic subscribed before login and never unsubscribed, full text in the body, and topics have no access control. | `client/lib/src/push/fcm_service.dart:41`, `client/lib/main.dart:34-41`, `server/internal/chat/hub.go:113-129` | Per-device tokens registered via an authenticated endpoint plus data-only pushes. See §10.7. |
| **H3** | Token validation is permissive (verified): a missing `exp` means the token never expires; a missing `aud` is accepted unless `AUTHELIA_AUDIENCE` is set (compose never sets it); `meowgram`/`meowgram-client` are always accepted; ID tokens are accepted as bearer tokens (no `typ` check). | `server/internal/auth/oidc.go:104-114, 157-200` | Require `exp`; compare `aud` to one configured value only; remove the hardcoded list; pass `AUTHELIA_AUDIENCE` in compose; decide whether the client sends access tokens (Authelia must issue JWT access tokens) or ID tokens, and check `typ` accordingly. |
| **H4** | Access token rendered on screen: the status banner prints `Endpoint: $target`, where `target` is the WS URL including `?token=<JWT>`. | `client/lib/src/screens/chat_screen.dart:185-208` | Show the URL without its query, or remove the banner from release builds. Long term, move the token out of the URL (AGENTS.md gap). |
| **H5** | Catch-up sync can leave permanent gaps: racy cursor, `system` items count as newest, one page only, silent failures. | `client/lib/src/services/sync_service.dart:71-129`, `client/lib/src/storage/local_message_repository.dart:65-69` | See §7.1 "Fix direction". |
| **H6** | Offline-first is broken by auth and push setup: `runApp` waits on `authController.initialize()` (refresh POST with **no timeout**) and on Firebase permission and subscription; any refresh failure, including offline, calls `logout()` and wipes tokens; timer and resume refreshes can race and reuse a rotated refresh token. | `client/lib/main.dart:27-46`, `client/lib/src/auth/auth_controller.dart:84-93, 169-186, 217-230`, `client/lib/src/auth/oidc_service.dart:76-125` | Start the UI first and init in the background; add timeouts; log out only on `invalid_grant`/401; make refresh single-flight (share one in-flight `Future`). |
| **H7** | Web login cannot complete (`Uri.base` read before the browser opens; verifier lost on the redirect reload; state check optional). Combined with "web build not served", the web client is unusable. | `client/lib/src/auth/oidc_platform_web.dart:13-39`, `client/lib/src/auth/auth_controller.dart:104-166` | `sessionStorage` for verifier and state, same-tab redirect, exchange on startup, mandatory state; serve `build/web` (separate container or Go `FileServer`). |
| **H8** | macOS sandbox entitlements are missing `network.client` (Debug and Release) and `network.server` (Release), so the app can't reach the backend or Authelia and the release build can't bind the 8088 login listener. | `client/macos/Runner/*.entitlements` | Add both keys and verify on a Mac (couldn't be run in this review). |

#### Medium

| ID | Finding | Where | Fix direction |
|---|---|---|---|
| **M9** | Possible server crash: after the hub evicts a slow client (`close(client.send)`), `ReadPump` can still send an error notice into that closed channel. A `select` does not protect against a closed channel, so it panics and takes down the process. Separately, shutdown order is reversed: `hubCancel()` runs before `srv.Shutdown`, so new upgrades block forever on `Register` and `ReadPump`'s deferred `Unregister` never returns. | `server/internal/chat/client.go:140-150`, `server/cmd/server/main.go:162-171` | Route all client-bound frames through the hub (or guard with a `closed` flag the hub owns); call `srv.Shutdown` first, then cancel the hub. |
| **M10** | No automatic WebSocket reconnect: after a drop, status stays `disconnected` until the user taps refresh. `connect()` also overwrites `_subscription` without cancelling it. | `client/lib/src/services/chat_websocket_service.dart:46-105` | Exponential-backoff reconnect with a fresh token; reconnect on app resume; cancel the old subscription and channel. |
| **M11** | `ChatInitializeRequested` is dispatched twice, and again on every 800 px breakpoint crossing; Bloc runs these concurrently. | `client/lib/src/screens/responsive_layout.dart:58-60`, `client/lib/src/screens/chat_screen.dart:49-51` | Initialize only in `ResponsiveLayout`; use a `droppable`/`restartable` transformer. |
| **M12** | `ChatState ==` compares list lengths only, so Bloc drops same-length updates (roster swaps, username changes, future edits). | `client/lib/src/bloc/chat_bloc.dart:112-123` | Use `listEquals` or `Equatable` with full lists. |
| **M13** | Hive cache is unbounded, includes system/error notices, is fully decoded and sorted on every read, and is **not cleared on logout** (a privacy issue on shared devices and web). | `client/lib/src/storage/local_message_repository.dart`, `client/lib/src/auth/auth_controller.dart:189-202` | Cache only `chat` items with an `id`; cap (e.g. last 1000); keep a stored cursor; clear on logout. |
| **M14** | Client ID mismatch: `meowgram` (AGENTS.md, server) vs `meowgram-client` (client, configs, scripts), masked by the hardcoded audience list. | `server/internal/config/config.go:129-131`, `client/lib/src/config/app_config.dart:57-60`, `client/config/*.json`, `deploy/scripts/build_all.*` | Standardize on `meowgram` per AGENTS.md and update the Authelia client in `purrbrews-containers`. |
| **M15** | Real domains in tracked files (`client/config/production.json`, both `.env.example` files, `client/.env.example`, `build_all.*` defaults, test fixtures, `config.go:172` and `app_config.dart:282` Immich defaults). | various | Placeholders in tracked files; real values in gitignored env/define files. |
| **M16** | Compose: Postgres and server published on all interfaces with a default DB password; `AUTHELIA_AUDIENCE`, `AUTHELIA_CLIENT_ID`, `AUTHELIA_DOMAIN` and `GOOGLE_APPLICATION_CREDENTIALS` not passed; the dev Traefik profile exposes an insecure dashboard plus the Docker socket. | `deploy/docker-compose.yml` | `127.0.0.1:` bindings, `${POSTGRES_PASSWORD:?}`, pass the auth vars, mount the FCM secret read-only. |
| **M17** | Input limits: 512 KB WS frames with no app-level text cap (also breaks FCM's 4 KB limit); `preferred_username` longer than 100 characters overflows `VARCHAR(100)`, so login fails with 500; no rate limiting. | `server/internal/chat/client.go:27`, `server/migrations/000001_*.up.sql:9` | Cap text (e.g. 4,000 characters) with an error frame; truncate usernames; simple per-client rate limit. |
| **M18** | `IMMICH_API_KEY` is designed as a client `--dart-define`, so the key would ship in every binary and in the web JavaScript. | `client/lib/src/config/app_config.dart:302-307` | Server-side Immich proxy for R3 (deferred media). |

#### Low

- `ParseSyncTimestamp`: the space-separated layout is unreachable (verified). (`server/internal/handler/sync.go:126-141`)
- Duplicate unique index on `users.authelia_sub` (migration 001 index plus migration 002 constraint).
- Desktop loopback page interpolates `error` into HTML unescaped; a stray `/callback` request with a wrong state aborts the login. (`oidc_platform_io.dart:157-170, 252-266`)
- The OIDC `nonce` is sent but never validated; ID-token claims are decoded without verification on the client. This is acceptable over TLS with PKCE, but drop the nonce or validate it.
- `dotenv.go` loads `../.env` before `deploy/.env`, and only the first file found, so a bare-metal run from `server/` ignores `deploy/.env`.
- Dockerfile: `golang:alpine` unpinned; `-extldflags '-static'` is a no-op with `CGO_ENABLED=0`.
- Presence frames broadcast every member's Authelia `sub`; the app bar shows the user's own `sub`.
- The double-tick (`done_all`) icon implies read receipts that don't exist.
- `client/android/gradlew` and `gradlew.bat` are gitignored; they are normally committed.
- `OIDC_SCOPES` env var is unused; `golang-migrate` pulls in `lib/pq` alongside `pgx` (could use the `pgx/v5` migrate driver).
- No `.gitattributes`: add `* text=auto eol=lf` (at least for `*.go`, `*.sh`, `*.sql`) so `gofmt` and shell scripts behave.
- 45 `flutter analyze` infos (`withOpacity` deprecations, unnecessary imports).

### 12.4 Status of AGENTS.md §4 "Known gaps"

| Gap | Status on 2026-10-07 |
|---|---|
| Audience not checked (`SkipClientIDCheck`) | **Description outdated.** `SkipClientIDCheck` is gone, but the replacement check is permissive (H3). Update AGENTS.md wording. |
| Hardcoded production values in `build_all.*` and runbook | Runbook fixed in this revision (placeholders). Still open in `build_all.*`, `client/config/production.json` and `.env.example` files (M15). |
| Dev defaults in compose | **Open** (M16). |
| Token in WebSocket URL | **Open**, and worse than described: the URL is shown on screen (H4). |
| Mobile sign-in | **Partly addressed**: `meowgram://callback` custom scheme on iOS/Android (§10.4.2). An App Link / Universal Link is still preferable, and the scheme must be registered in Authelia. |
| Web build not served | **Open**; web login is also broken (H7). |
| No backups | **Open**. |

### 12.5 Documentation drift

- **`roadmap.html`** references files that don't exist (`deploy/traefik/`, `deploy/authelia/configuration.yml`, `server/internal/auth/verifier.go`, `server/internal/hub/*`, `client/lib/src/services/auth_service.dart`, `client/lib/src/blocs/`). It also claims "dynamic port allocation" for the loopback (actually fixed at 8088), "mutex synchronization" in the hub (AGENTS.md explicitly forbids it), Let's Encrypt and HTTP→HTTPS in compose (absent), macOS network-client entitlements (absent), and "22/22 tests" (actually 40 client tests, with the Go suite broken). Treat it as aspirational until it's regenerated from the code.
- **`README.md`** still describes the echo-server phase (AGENTS.md acknowledges this; it should be rewritten or reduced to a pointer here).
- **This runbook** previously claimed tests were passing, `Runner.entitlements`, `AppConfig.initialize()`/runtime `.env` loading, a 512-byte message limit, a schema snippet that didn't match the migration, gitignored FCM credentials, compose injection of FCM credentials, and a registry-push rollout. All of these are corrected above.

### 12.6 Recommended order of work at release 1.0.1

This is the plan recorded before review hardening; items addressed by the current
branch are summarized in §12.10.

Items 1–6 of the original plan were completed in release 1.0.1 (§12.9). Remaining, each on its own branch per AGENTS.md §1:

1. `feat/fcm-device-tokens`: per-device push tokens via an authenticated endpoint, with data-only pings (replaces topic pushes).
2. `feat/ws-ticket-auth`: move the access token out of the WebSocket URL (`Sec-WebSocket-Protocol` or a short-lived ticket).
3. `feat/serve-web`: serve `client/build/web` (separate container or Go `FileServer`) so `https://meow.<domain>/` works.
4. `chore/db-backups`: scheduled `pg_dump` for roastery (AGENTS.md gap).
5. Owner decision on the client ID (`meowgram` vs `meowgram-client`), then align AGENTS.md, Authelia and the defaults.
6. Low-priority items in §12.9 (rate limiting, `.gitattributes`, Docker base-image pin, duplicate index, `gradlew`).

### 12.7 Secrets scan (2026-10-07)

**Scope.**
- [gitleaks](https://github.com/gitleaks/gitleaks) (latest Docker image), run with the repo mounted **read-only** and `--redact`; no secret values were printed.
- `gitleaks git --log-opts=--all`: every commit on all 21 local branches (including unpushed ones) and the fetched remote branches.
- `gitleaks dir`: the full working tree, including gitignored files.
- `git log --all --diff-filter=A`: checked for sensitive file types ever added to history.

**Result: no real secret has ever been committed.**

| Finding | Location | Verdict |
|---|---|---|
| 6 × `gcp-api-key` | `client/lib/firebase_options.dart` (5), `client/android/app/google-services.json` (1), since `72e3115` (PR #15 only) | Firebase **client** keys, public by design. Restrict them in Google Cloud console: Android → package + SHA-1, iOS → bundle ID, Web → HTTP referrer, all → Firebase APIs only. They are also what lets any install subscribe to the `room_lounge` topic (H2). |
| 1 × `jwt` | `client/test/widget_test.dart` | False positive: fake test token (`sub` + `preferred_username` only, signature `dummySignature`). |
| `POSTGRES_PASSWORD` | `deploy/.env` (gitignored, never committed) | Expected location. Strong (64 chars), not the dev default; `deploy/.env` also binds ports to `127.0.0.1`. |
| Copies of the above | `client/build/test_cache/*.dill` | Build output, gitignored; removed by `flutter clean`. |
| Dev password `meowgram_secret_dev_change_in_production` | `.env.example` files, compose defaults | Placeholder, not live; still replace the compose fallback with `${POSTGRES_PASSWORD:?}` (M16). |
| Sensitive files ever added | — | None. Only `*.example` templates have ever been committed. |

**Gap found:** the root `.gitignore` did not cover the FCM service-account JSON or APNs `.p8` keys that PR #15 requires (keystores and `key.properties` are covered by `client/android/.gitignore`). Fixed on `chore/secrets-hygiene`, which also adds a `.gitleaksignore` for the 7 reviewed findings so future scans only show new hits. **Recommended:** enable GitHub secret scanning with push protection on `purrMonster/meowGram`.

### 12.8 Branch state

All six branches listed in the original review (`feat/push-notifications`, `docs/adr-updates`, `feat/auto-login`, `feat/background-sync`, `feat/notifications`; `fix/traefik-ws-routing` was never pushed) were merged into `main` on 2026-10-07 as PRs #15–#19. That merge left `client/lib/main.dart` uncompilable (an unclosed `catch` from combining the FCM and background-sync startup code). Release 1.0.1 starts from that `main` (`5370cf9`) and fixes it; the assessments of those branches are addressed in §12.9.

The local-only `fix/traefik-ws-routing` branch is superseded by PR #13 and should be deleted.

### 12.9 Release 1.0.1 resolution

Verification for 1.0.1:
- **Server**: `go vet` clean; `gofmt` clean; `go test -race -count=3 ./...` passes.
- **Client**: `flutter analyze` reports no issues; `flutter test` passes 54/54; `flutter build web --release` succeeds.
- **Secrets**: gitleaks over all refs and the working tree reports no leaks (with the `.gitleaksignore` baseline).
- **Compose**: `docker compose config` validates and refuses to run without `POSTGRES_PASSWORD`.

| ID | Status | Resolution |
|---|---|---|
| H1 Go tests don't compile | ✅ Fixed | `NewHub(logger, publisher)`; tests updated, plus new hub safety tests |
| H2 Push leaks chat content | ✅ Fixed (interim) | Content-free, collapsed, throttled pushes; subscribe only while signed in; legacy subscriptions removed. **Open:** per-device tokens |
| H3 Permissive token validation | ✅ Fixed | `exp` + `aud` mandatory; strict `AUTHELIA_AUDIENCE`; no hardcoded audiences; default client ID `meowgram-client` |
| H4 Token rendered on screen | ✅ Fixed | WS URL redacted everywhere it is shown. **Open:** token still travels in the WS query string (AGENTS gap) |
| H5 Sync gaps | ✅ Fixed | Cursor snapshot before connect/after drop, paging, retry, `X-Has-More` |
| H6 Offline-first broken by auth | ✅ Fixed | Local-only startup; single-flight refresh; logout only on 400/401; timeouts |
| H7 Web login | ✅ Fixed | `sessionStorage` PKCE + same-tab redirect + exchange on startup. **Open:** web bundle not served |
| H8 macOS entitlements | ✅ Fixed | `network.client`/`network.server`. **Verify on a Mac** (incl. Keychain) |
| M9 Hub panic / shutdown deadlock | ✅ Fixed | Only the Hub goroutine sends to/closes client channels; non-blocking ops after `Done()`; listener stops first |
| M10 No auto-reconnect | ✅ Fixed | Backoff 1–30 s with fresh token; reconnect on resume and token refresh |
| M11 Double init | ✅ Fixed | Idempotent `ChatInitializeRequested` |
| M12 `ChatState` equality | ✅ Fixed | Compares contents (`listEquals`) |
| M13 Cache hygiene / logout | ✅ Fixed | Chat-only, capped 2,000, purged legacy entries, cleared on logout |
| M14 Client ID mismatch | ⚠️ Partly | Server default aligned with the deployed `meowgram-client`; AGENTS.md says `meowgram`. **Owner decision** |
| M15 Real domains in tracked files | ✅ Fixed (tip) | Placeholders + gitignored `*.local.json`. History still contains them |
| M16 Compose defaults | ✅ Fixed | Required password, loopback ports, auth/FCM vars, secrets mount |
| M17 Input limits | ✅ Fixed | 4,000-character messages; usernames truncated to 100. **Open:** rate limiting |
| M18 Client-side Immich key | ✅ Fixed | Define removed; must be a server-side proxy |
| Merge: `main.dart` doesn't compile | ✅ Fixed | Startup rewritten (local-only before `runApp`) |
| Merge: notification spam | ✅ Fixed | Live chat from others, background only |
| Merge: background sync unsafe | ✅ Fixed | Opt-in, Android only, never touches Hive in the background isolate |
| Merge: failing deep-link test | ✅ Fixed | Test updated to the intended error propagation (`7267bdd`) |
| Low: timestamp layout, HTML escaping, stray callbacks, `withOpacity`, mock rooms, config test isolation | ✅ Fixed | |
| Low: duplicate unique index, nonce not validated, `gradlew` gitignored, CRLF (`.gitattributes`), `golang:alpine` unpinned | Open | Low risk; left out of a stability release on purpose |

**Open at release 1.0.1**: token in the WebSocket URL; web bundle not served; no database backups; per-device push tokens; rate limiting; the `google-services` Gradle plugin `4.3.15` alongside AGP `9.1.0`. The current branch's status is in §12.10.

### 12.10 Review hardening

The changes below are prepared on `fix/review-hardening` and have not been
deployed. They address the findings from the 2026-10-10 whole-codebase review.

| Finding | Change in this branch | Remaining deployment action |
|---|---|---|
| Bearer token in WebSocket URL | `POST /api/ws-ticket` verifies the bearer token and issues a random, hashed-in-memory ticket that is one-use and expires after 30 seconds. The WebSocket consumes the ticket; the client redacts auth query values from displayed URLs. | Rebuild both client and server together. Existing access-token WebSocket URLs stop working. |
| ID tokens accepted as API credentials or loose token matching | `AUTHELIA_AUDIENCE` is required at startup and is the only accepted audience. Issuer and audience claims are compared exactly (apart from a trailing issuer slash); alternate issuer schemes, domain aliases, and query-string bearer tokens are rejected. | Configure Authelia to sign JWT access tokens for the app API audience. Authelia defaults to opaque access tokens, which this JWKS verifier cannot validate; see [Authelia OIDC integration](https://www.authelia.com/integration/openid-connect/introduction/). |
| Sync gaps at page boundaries and large catch-up windows | Sync cursor is `(created_at, id)`, and both foreground and Android background sync continue through full pages. | Existing background timestamp-only cursors are accepted and may replay same-time messages once; UUID deduplication makes that safe. |
| Web frontend had no deployment route | Compose builds Flutter web assets from the repo, serves them with unprivileged Nginx, and routes the host catch-all to the frontend while backend paths retain priority. Local web bind defaults to `127.0.0.1:8081`. | Rebuild and start the `web` service. Configure production `APP_DOMAIN`, `API_BASE_URL`, `WS_BASE_URL`, and Authelia issuer in the ignored deploy environment. |
| No scheduled database dump | Compose starts a daily `pg_dump` service with owner-only files and 14-day local retention by default. Restore instructions are in `deploy/backups/README.md`. | Backups share the deployment host; configure off-host copying and verify restores before relying on disaster recovery. |
| Development proxy exposed insecure dashboard/socket | Optional development Traefik now uses static file routing, binds to loopback, disables the dashboard, and has no Docker socket mount. | None for the dev profile. Production continues to use the externally managed reverse proxy. |
| CORS implicitly allowed the app hostname over HTTP | Origin checks now accept only configured origins; default production/staging origins use HTTPS, while development defaults include localhost ports used by the web client. | Set `CORS_ORIGINS` explicitly for every deployed web origin. |
| Empty environment values could be overwritten by ignored `.env` files | Dotenv loading now respects environment-variable presence, even when the value is explicitly empty; this also keeps config tests isolated from local secrets. | None. |
| Manual reconnect could be ignored while connected or start duplicate handshakes | Reconnect now updates the current token/endpoint and starts exactly one new ticket and socket attempt; stream errors also schedule recovery. A concurrent sync no longer clears its pending cursor. | None. |
| PowerShell build could claim success after failure | The packaging script checks every Flutter/Docker native exit code and stops on error. | None. |
| Client ID mismatch | Client, server, examples, and build defaults now use `meowgram`, as specified in AGENTS.md §2. | Update the Authelia client registration in `purrbrews-containers` before deploying; this branch does not alter that repo or the live deployment. |

The original review-hardening commit was prepared without running the Go and
Flutter suites. Follow-up verification for this branch is recorded in §12.11.
Both suites must pass before requesting a merge, per AGENTS.md §1.3. No live
deployment or external Authelia configuration was changed.

### 12.11 Full codebase re-audit

Follow-up refactors on `refactor/full-codebase-audit`:

| Finding | Change | Remaining action |
|---|---|---|
| OIDC issuer aliases and audience normalization accepted values other than the configured claims | Issuer matching now requires the configured issuer (trailing slash normalized); audience matching is exact and case-sensitive. Future `iat` values outside clock skew are rejected. | Configure Authelia with the exact issuer and API audience values. |
| HTTP auth still accepted access tokens in a query parameter | Protected HTTP routes now accept bearer tokens only in `Authorization`; URL query tokens no longer authenticate. | None. |
| CORS automatically allowed the app hostname over HTTP, including in production | Only explicitly configured origins match. Production/staging defaults are HTTPS; Compose leaves an empty allow-list for environment-aware defaults. | Set `CORS_ORIGINS` explicitly for deployed origins. |
| Empty environment variables were overwritten from ignored dotenv files | Dotenv loading now respects variables present in the process even when empty, making environment precedence predictable and config tests isolated. | None. |
| Manual reconnect could be ignored or start duplicate ticket handshakes | Reconnect configures token and endpoint before starting one forced reconnect; stream errors schedule recovery. Concurrent sync attempts retain the pending cursor. | None. |
| Sync SQL relied on implicit parameter type inference for an empty UUID cursor | The cursor parameter is explicitly treated as text and converted with `NULLIF` before UUID comparison. | None. |
| Local OIDC issuer detection matched hostnames containing the word `localhost` | Development HTTP is now selected only for an exact loopback hostname/IP; lookalike public hostnames default to HTTPS in both client and server config. | Use an explicit issuer URL when Authelia is behind a nonstandard local proxy. |
| User identity uniqueness had two equivalent indexes | Migration `000003` removes the standalone index while preserving the unique constraint and all rows; its down migration recreates the index. The Go builder image now pins its toolchain to 1.27.1. | The additive migration runs on normal server startup; no manual data operation is required. |

Remaining gaps confirmed during the re-audit and still tracked in AGENTS.md/runbook: per-device FCM tokens (topic subscriptions remain public), OIDC nonce persistence and validation in the client, App Links / Universal Links registration with Authelia, off-host backup and restore drills, API rate limiting, and Android Google Services plugin compatibility. These need separate implementation or deployment work; no external identity configuration was changed here.

Verification attempted for this audit: `go test ./...` and `flutter test` could
not start because Go and Flutter are not installed or available on PATH in the
review environment. Docker Compose configuration validation, PowerShell script
parsing, and `git diff --check` passed. Shell syntax parsing could not run
because the available Bash launcher was denied by the environment. The graph
utility launcher also failed before extraction; the audit continued through
direct source inspection. No deployment or external Authelia configuration was
changed.

### 12.12 Reproducible scratch verification (2026-10-11)

`test/scratch-verification` includes the two previous hardening commits and adds
`deploy/verify.compose.yml`, PowerShell/POSIX entry scripts and GitHub Actions.
The stack has an internal, disposable PostgreSQL database with no published ports;
trust authentication is confined to this scratch network. It never loads deploy
credentials or mounts a live data volume. Go 1.27.1 and Flutter 3.44.4 run in
containers; the Flutter lockfile now matches that pinned SDK. The wrapper scripts
clean up their own project and volumes on exit. `.gitattributes` enforces LF for
shell scripts and source files.

Real execution found and repaired two failures missed in the earlier audit:
- Background sync dereferenced a nullable cursor and did not compile.
- Migration 000003 could not drop an index referenced by the messages foreign key.
  It now recreates that foreign key atomically against the remaining unique
  constraint, validates it, and preserves all rows. This migration was exercised
  only in the disposable database; live migration execution is not authorized.

Regression coverage includes ticket identity isolation, expiry, concurrent
single-use consumption, endpoint authentication/cache headers, a real loopback
WebSocket ticket/reconnect exchange and PostgreSQL pagination across 1001 messages
sharing one timestamp. A dump is restored into a second scratch database and
checked against a probe plus message count. This validates the restore mechanism;
it does not establish off-host storage or production recovery readiness.

Results: Go tests with race detection and Go vet passed; PostgreSQL pagination
and migration tests passed; dump/restore drill passed; Flutter analysis reported
no issues; all 55 Flutter tests passed; release web build passed. The web build
reports an existing optional Cupertino font warning. Native OS builds and live
service configuration are tracked separately.

### 12.13 OIDC login binding

`fix/oidc-nonce` persists the random nonce alongside PKCE state in web session
storage and requires it for native and web code exchanges. Before saving a new
session, the client verifies the ID token's RS256 signature against configured
JWKS, exact issuer, client audience/authorized party, subject, expiry, issuance
time, optional not-before and nonce. Unsigned, malformed, forged and mismatched
responses fail closed with a generic error that cannot include token contents.
The implementation follows OpenID Connect Core §3.1.3.7:
https://openid.net/specs/openid-connect-core-1_0.html#IDTokenValidation

No endpoint or credential is added. Existing AUTHELIA_JWKS_URL must be reachable
from the client; for web this also requires the provider's CORS policy to permit
the app origin. Old in-flight web sign-ins without a saved nonce must restart.
Tests generate ephemeral RSA keys and emulate token/JWKS responses, requiring no
live provider. Flutter analysis is clean and all 66 tests pass.
Release web build also passed with the nonce and signature checks enabled.

### 12.14 Authenticated device notifications

`feat/authenticated-device-push` removes all server topic sends. Authenticated
PUT/DELETE requests to the configured device endpoint register/revoke a token;
ownership comes exclusively from verified identity, never request JSON. Migration
000004 adds a device table. Its down migration intentionally preserves rows and
schema; removing that data requires separate owner authorization.

| Setting | Server env / client define | Default |
|---|---|---|
| Device registration endpoint | `PUSH_DEVICE_ENDPOINT` | `/api/push/devices` |

Registrations expire after 24 hours without renewal. The app renews at sign-in,
access-token/device-token changes and every 12 hours while running. Logout queues
revocation after any in-flight registration and invalidates the Firebase token,
even if API revocation fails. Legacy public topic subscriptions are removed.
The sender pages active registrations in batches of 500 and removes tokens the
provider reports as unregistered. Notifications remain content-free and collapsed.
Neither tokens nor provider error bodies are logged. Web/Windows push remains
unsupported; their chat and local notification behavior is unchanged.

Scratch verification covers anonymous rejection, owner spoofing, bounded request
bodies, JSON validation, registration/expiry/ownership transfer/revocation against
PostgreSQL, authenticated client requests and 1001 mocked provider recipients.
It needs no Firebase project or service-account key. Live provider delivery and
OS permission behavior still require device checks. Provider revocation is not
instantaneous: queued OS notifications cannot be recalled, and a disabled account
may receive content-free activity until its device lease expires (at most 24h).

Verification: Go race tests and vet passed, Flutter analysis passed, all 68 Flutter tests passed, and the release web build passed.

### 12.15 Request and message budgets

`feat/request-rate-limits` adds bounded, concurrency-safe token buckets. HTTP
requests share a process-wide ingress budget before expensive authentication;
verified subjects then share a budget across ticket, sync and device endpoints.
A subject's message budget is shared across all sockets and reconnects and is
checked before database writes. Rejected frames get an error and are not broadcast.
Health endpoints remain available. Forwarded IP headers are not trusted for limits.

| Server environment setting | Default | Meaning |
|---|---:|---|
| GLOBAL_RATE_PER_MINUTE | 6000 | Process-wide ingress refill |
| GLOBAL_RATE_BURST | 200 | Process-wide burst |
| API_RATE_PER_MINUTE | 120 | Refill per verified subject |
| API_RATE_BURST | 30 | API burst per subject |
| MESSAGE_RATE_PER_MINUTE | 60 | Message refill per subject |
| MESSAGE_RATE_BURST | 10 | Message burst per subject |

Values must be positive integers up to 1,000,000. Buckets are capped at 10,000
identities with idle eviction. Budgets reset on server restart and are per server
process; a multi-replica deployment would need shared enforcement. HTTP rejections
return 429 and Retry-After (exposed through CORS). Foreground catch-up sync waits
and retries its current UUID page, refreshing the bearer if available; disposal
cancels a pending retry. This prevents throttling from restarting a large backlog.


Verification: Go race tests and vet passed; Flutter analysis is clean; all 69 Flutter tests and the release web build passed.

### 12.16 Platform and integrated verification

`test/platform-verification` combines the preceding review branches and adds a
real HTTP/WebSocket integration test with a locally emulated RSA/JWKS issuer.
It rejects an incorrect audience, exchanges a signed access token for a ticket,
rejects ticket replay, checks persistence before the observed broadcast, retrieves
the message through sync, and registers/revokes a device through authenticated
HTTP requests. Keys exist only in test memory. No production identity settings
or credentials are needed.

The Android scratch build exposed missing core library desugaring required by
the notifications plugin. The app now enables it with `desugar_jdk_libs:2.1.4`,
following [Android's configuration guidance](https://developer.android.com/studio/write/java8-support.html).
The `verify-android` Docker target installs the Android SDK and verifies the
command-line tools archive checksum. It generates a synthetic Firebase config,
uses disposable debug signing, and limits Gradle memory/workers inside the image.
Run `deploy/scripts/verify.ps1 -Android` or `sh deploy/scripts/verify.sh --android`;
CI also runs this target independently. SDK licenses are accepted in the image.
This checks packaging compatibility, not Firebase delivery or release signing.

The default harness also builds the production web image and verifies non-root
Nginx startup, SPA callback fallback, uncached HTML and the bootstrap asset,
without publishing a host port.

External acceptance gates remain explicit: the owner must align the Authelia
registration/client ID and JWKS CORS policy; establish and register mobile
App/Universal Links with actual association/signing identities; test delivery on
a real authorized Firebase device; provision an off-host backup destination; and
verify platform-specific behavior on Apple/Windows devices. Scratch provider,
database and protocol tests complete the emulatable checks but cannot establish
these real-world properties. No live deployment was changed.

Verification on 2026-10-11: fresh-database Go race tests and vet passed; the
dump/restore drill passed; Flutter analysis reported no issues and all 69 tests
passed; release web and production backend images built; the non-root web smoke
check passed; Android debug APK compilation passed after enabling desugaring.
Existing build warnings remain for the optional Cupertino font, Android SDK XML
metadata, and Firebase/workmanager plugins' future Kotlin migration. These did
not prevent the verified builds. Release signing and Apple native builds were
not exercised.

## 13. Release 2 planning

Original decision recorded 2026-10-15, updated through 2026-10-21. Identity and
authentication foundations are integrated from epic 2.3; send and sync are
implemented in epic 2.4, with Basic disabled until authorized rollout. No deployment is claimed. See the [release plan](docs/releases/release-2/README.md),
[API design](docs/releases/release-2/api-design.md) and
[delivery plan](docs/releases/release-2/delivery-plan.md).

Owner-approved scope as of 2026-10-20: R2 contains API Epics 2.3–2.5 only; Immich media Epics 2.1–2.2 are deferred to R3 unchanged. R2.1 channels is planning only. People
continue using Authelia OAuth. The owner approved dedicated bot Basic Auth over
HTTPS, restricted to the message send/read HTTP endpoints and gated by a
configured LLDAP group (suggested name: `meowgram-api-bots`). Every Basic request
must validate the password and current group membership over encrypted LDAP,
without positive authentication caching. Directory failure denies bot access.
Group membership grants both reading and sending in the single lounge.

This is a narrow implemented exception to the OIDC-only authentication mandate.
It does not add local passwords, user registration or self-issued tokens.
Basic Auth cannot obtain WebSocket tickets, register push devices or authorize
media access. Human bearer authentication keeps its existing policy and does
not depend on directory availability. Group removal blocks subsequent requests
after the change is visible to the directory; already-authorized requests may
finish. Revocation must preserve local profiles and message history.

The configurable send path defaults to `POST /api/messages`;
`GET /api/messages/sync` retains its existing pagination contract. Transactional
per-principal idempotency and the shared HTTP/WS message service are implemented.
Current settings and behavior are in §13.9 and the API design.

Directory schema/transport compatibility and an additive stable identity mapping
were verified in the tasks below. The existing Authelia subject foreign
key must not be repurposed as an unchecked LDAP username. Bot OAuth, granular
read/send roles, email and bot attachments are deferred from API v1.

No live deployment, external identity configuration, directory group/account,
credential or database was changed for this plan. Those operations retain the
owner-approval boundaries in AGENTS.md. Application verification remains a
release gate; this planning record makes no new claim of passing code tests.

### 13.1 Directory compatibility investigation (2026-10-17)

`feat/ust-2.3.1-directory-identity` adds a disposable, network-isolated LLDAP
v0.6.3 probe; run `deploy/scripts/verify-directory.ps1` or its `.sh` counterpart.
Verified LDAPS, strict-readonly queries, direct membership removal, password
rotation, stable UUID after display-name changes, and distinct UUID after
account recreation passed. StartTLS is unavailable in this fixture; login-ID
rename is not supported by the tested update API. The owner confirmed deployed
version 0.6.3; live transport and configuration have not been inspected.

The [identity investigation](docs/releases/release-2/directory-identity.md)
selects separate bot principal/directory mapping tables, a new bot sender FK,
and preservation of all existing OIDC sender values. A sender-kind discriminator
and corresponding client changes are required to prevent human/bot identity
collisions. That investigation itself added no application migration or bot
authentication; subsequent implementation is recorded in §§13.3–13.6.
The original proposal's StartTLS option is deferred and a stable directory
namespace becomes a proposed server-only setting. Final implemented settings
will enter the configuration tables with the implementing branches.

All fixture credentials and certificates are generated inside the disposable
container and discarded. No live service, credential or data was accessed.

Verification on 2026-10-17: the v0.6.3 directory probe passed; the repository
scratch harness passed Go race tests and vet, PostgreSQL integration and
dump/restore checks, Flutter analysis and tests, release web build and non-root
web runtime smoke checks. The existing optional Cupertino font warning remains.
PowerShell/POSIX wrapper syntax, release-document local links and whitespace
checks passed. No Android or Apple native build was run for this investigation.

### 13.2 Release branch hierarchy (2026-10-17)

The owner requested release/epic/task integration for divided work. R2 now uses
`release/r2` above five epic branches; the current directory investigation is
a task under `feat/r2-epic-2.3-bot-identity`. PRs target the immediate parent,
with the final R2 PR targeting `main`. Release-wide planning targets the release
directly. AGENTS.md records this workflow for future similarly structured work;
standalone changes continue to branch from updated main. The exact branch map
and local/uncommitted status are in the
[delivery plan](docs/releases/release-2/delivery-plan.md#branch-hierarchy).

#### Shared message service historical record (UST-2.4.1, 2026-10-17)

On 2026-10-17, the owner requested continuing independent R2 work while merges
are deferred. `refactor/ust-2.4.1-shared-message-service` branches from and will
target `feat/r2-epic-2.4-message-api`, which targets `release/r2`. See the
[task delivery plan](docs/releases/release-2/message-service-delivery-plan.md)
for scope and preservation of the uncommitted planning/investigation work.

`chat.MessageService` centralizes principal message budgets, whitespace trimming,
the 4,000-rune limit, bounded database writes and publication of committed rows.
The WebSocket adapter retains raw-text/JSON decoding and existing error frames.
Binary/empty attempts still consume budget. Services created through the Hub
share its limiter across transports and reconnects. The Hub continues to own
client fan-out, slow-client eviction and coalesced content-free notifications.

The service returns a committed message alongside a distinct publication error
if the Hub has stopped. Persistence failures never publish. This is a foundation
for HTTP sending, not an HTTP endpoint or idempotency implementation. No new
configuration, authentication behavior or database migration is introduced.

Verification on 2026-10-17: the scratch harness passed Go race tests and vet,
PostgreSQL integration and dump/restore checks, Flutter analysis, all 81 Flutter
tests, the release web build and production web runtime smoke checks. New
service tests cover commit-before-publication, failed/cancelled writes, Unicode
limits, concurrent shared budgets, principal isolation and durable results on
publication failure. Native platform builds were not rerun for this server
refactor. No live deployment was changed.

### 13.3 Bot principals (UST-2.3.3, 2026-10-17)

`feat/ust-2.3.3-bot-principals` targets the bot-identity epic; merged as #29 into epic 2.3; release integration remains pending. The [task delivery plan](docs/releases/release-2/bot-principals-delivery-plan.md)
records the branch hierarchy, migration/rollback constraints and integration needs.

Migration 000005 adds separate bot principal and directory identity tables.
Mapping keys are provider (`lldap`), stable directory namespace and directory
UUID. Concurrent first provisioning creates one principal; display names are
labels only. New bot messages reference that local UUID and existing human
messages retain their OIDC sender FK. A constraint requires exactly one sender.
Down migration retains schema/data and does not make old binaries compatible.

REST and WebSocket messages now carry `sender_kind`; Flutter caches it, labels
bots and compares kind plus ID for self-message and notification behavior.
Missing kind means legacy human data. Clients must be upgraded before enabling
bots. This task adds no endpoint, settings, credentials or authentication grants.
LDAP authorization and HTTP sends remain separate tasks; profile existence must
never substitute for current group membership. No live deployment was changed.

Verification on 2026-10-17: Go race tests and vet passed, including a dedicated
disposable database upgraded from populated schema v4 to v5; concurrent mapping,
rename/recreation, directory separation, exact human/bot sender-ID collisions,
sender constraints and retained history passed. Backup/restore, Flutter analysis,
all 83 Flutter tests, release web build and production web smoke checks passed.
Native builds and live LDAP authorization were not exercised. Migration 000005
was executed only against disposable verification databases.

### 13.4 Bot authentication gate (UST-2.3.2)

`feat/ust-2.3.2-bot-auth` targets `feat/r2-epic-2.3-bot-identity`.
See the [delivery plan](docs/releases/release-2/bot-auth-delivery-plan.md) for
branch ancestry, integration steps, security boundaries and verification.
Merged as #30 into epic 2.3 and integrated into release/r2 via #38. Historically, this task supplied a reusable LDAP/message gate;
it did not enable a public bot route. Setting the feature flag true rejected
startup until message API integration replaced that guard in #40. Current behavior is in §13.9.

| Server setting | Default / meaning |
|---|---|
| `BOT_BASIC_AUTH_ENABLED` | `false`; implemented, enable only for the authorized rollout |
| `BOT_LDAP_URL` | Required when constructing the gate; `ldaps://` origin only |
| `BOT_LDAP_BASE_DN` | Required people search base, e.g. `ou=people,dc=example,dc=com` |
| `BOT_LDAP_READER_DN` | Required least-privilege reader DN |
| `BOT_LDAP_READER_PASSWORD_FILE` | Required host-local file, mounted under `/run/secrets` |
| `BOT_LDAP_ALLOWED_GROUP` | Required full group DN, e.g. `cn=bots,ou=groups,dc=example,dc=com` |
| `BOT_LDAP_DIRECTORY_NAMESPACE` | Required stable directory instance identifier; max 255 characters |
| `BOT_LDAP_CA_FILE` | Empty uses system roots; optional PEM extends trust |
| `BOT_LDAP_TIMEOUT` | `5s`; total auth deadline, greater than zero and at most `30s` |
| `BOT_LDAP_MAX_CONCURRENT` | `8`; process-local operations, range 1..128 |
| `BOT_TRUSTED_PROXY_CIDRS` | Empty trusts no forwarded HTTPS claims; explicit peer CIDRs only |

All settings are server-only and wired into Compose; no credentials are tracked.
Reader-secret files contain 1..4096 bytes; a final CRLF/LF is removed, spaces
preserved. Restart after reader-secret rotation. Bot passwords are never cached.
Use a reader in LLDAP's `lldap_strict_readonly` group with visibility of the
configured people base, `entryUUID`, `uid` and `memberOf`.

Each authentication performs a reader lookup, isolated password bind and fresh
UUID/group lookup over verified LDAPS, under bounded concurrency and a shared
deadline. Bad credentials return 401, valid nonmembers 403, dependency failures
503. Group removal affects subsequent requests. Only GET sync and POST message
paths can admit Basic; human OIDC, WebSocket tickets, push and media stay separate.
No local token is issued. HTTPS proxy trust requires explicit peer CIDRs and a
proxy that overwrites X-Forwarded-Proto and rejects plaintext before forwarding.
Do not change live ingress or provision reader credentials without owner approval.

### 13.5 Migration and integration hardening (2026-10-18–21)

PRs #28–#30 are owner-merged into epic 2.3. Migration 000005's up file now
uses repeatable table/column/index creation and a relation-scoped pg_constraint
guard for messages_exactly_one_sender. Its non-destructive down file and comment
are unchanged. A one-step rollback followed by Up preserves human and bot rows
and returns version 5, clean. Real golang-migrate file-source tests cover that
cycle, repeated up SQL and partially applied DDL prefixes. This does not silently
clear an already-dirty migration: inspect its actual state before any explicitly
reviewed recovery; do not blindly force the version or remove retained data.

DB timestamp comparisons now normalize to UTC; both UTC and Asia/Kolkata run
in verification. The /verification safety guard remains; tests skip explicitly
for other database names. Scratch harness runs supply the guarded database.
Parent merges preserved both directory and bot-auth CI jobs before verify,
chronological runbook entries and tidy-clean Go modules. Published history was
not rebased or force-pushed. Detailed evidence is in the UST-2.3.3 and UST-2.3.2
story logs under docs/releases/release-2/log/.

### 13.6 Stable bot login usernames (UST-2.3.4, 2026-10-21)

The gate requests uid, entryUUID and memberOf and checks identity stability
across the password bind. Username comes from the verified uid, not cn or the
case/spelling supplied in Basic Auth. Missing, ambiguous or invalid uid fails
closed. The existing 100-character bound is enforced without truncation.
RepositoryResolver passes this identity to BotRepository; only first provisioning
writes the username. Display-name changes do not rewrite the stored value.
Deleting/recreating an LLDAP account changes its directory UUID and therefore
creates a new principal, retaining old messages under the old principal.

There is no migration, display_name column or backfill. Existing experimental
profiles retain their stored names, even if older code supplied cn. Inspect such
profiles under owner authorization before a pilot; do not infer uid from a label
or rewrite history. Human and bot usernames are not cross-checked for uniqueness.
Consumers, including pourOver, identify a sender by sender_kind plus sender_id.
Human OAuth and profile behavior remain unchanged. See the
[stable username contract](docs/releases/release-2/stable-bot-usernames.md).

At the identity-only stage the gate was an unactivated foundation. BOT_BASIC_AUTH_ENABLED defaults to
false; #40/#41 now wire the message routes when explicitly enabled. It
returns 429 with integer Retry-After at least 1 for exhausted budgets, and 503
with Retry-After for directory/resolution unavailability. The integrated API supplies these budgets; it must
supply budgets allowing at least 30 requests/minute per bot and a shared ingress
budget that permits a bot polling every 3 seconds plus replies. These are
acceptance requirements; Basic remains disabled by default for rollout.

Fresh verification: 133 Go test/subtest passes in each of UTC and Asia/Kolkata,
with race detection and vet clean; one TestLLDAP skip per generic suite, run
separately against pinned LLDAP 0.6.3 (PASS, 2.78s). Restore passed, Flutter
analysis clean, 83 Flutter tests passed, release web build and non-root runtime
smoke passed. New tests: TestDirectoryUsesVerifiedUIDNotDisplayName,
TestDirectoryRejectsInvalidOrChangingUID (seven subtests), and
TestGateStableUsernameAndRecreatedPrincipal (httptest plus real PostgreSQL).
Native builds and live deployment checks were not run. Evidence:
[completion log](docs/releases/release-2/log/2026-10-21-UST-2.3.4.md).

### 13.7 Other completed work and approved release scope (2026-10-21)

#31's shared message service and #39's identity synchronization are merged into
epic 2.4. MessageService.Send and SendHistory preserve SenderKind; bot/human
publication regressions cover both. #40 adds HTTP send and durable idempotency,
and #41 adds bot sync and the example. See §13.9 for the integrated contract.

#32's Immich contract is merged into epic 2.1 and stands unchanged for R3. It
pins the investigated v3.3.3 contract, server-held credentials, streaming proxy,
asset authorization and owner checks; it is not a deployed media feature. Keep
published epic names. Never merge epic 2.1/2.2 into release/r2; their future PRs
target release/r3, created only when R3 begins. Combine identity/ingress owner
checks with media M1–M4 and preserve endpoint/placeholder-host roadmap fixes at
that future integration. No media runtime is claimed verified here.

#33 is merged into release/r2 and supersedes older media-inclusive plans:
R2 = authenticated lounge message API (2.3, 2.4, API-only 2.5), goal pourOver live;
R2.1 = channels proposal only; R3 = Immich (2.1, 2.2). Channels planning specifies
nullable UUID channel_id for the existing lounge, membership authorization with
403 for non-members, filtered sync, send channel_id, bot membership management,
channel-scoped WebSocket/push delivery and Flutter/cache migration. No channel
implementation is authorized. The owner approved the AGENTS.md bot exception
status correction in the epic 2.4 fold; AGENT_PLAYBOOK.md remains unchanged.

The release-parent delivery-plan, api-design, merge-queue and channels proposal
are authoritative. At epic integration retain those scope-approved copies when
older epic documents conflict. The scope estimate was 6.5–12 engineering days
(52–96 hours), or 8.5–15 days (68–120 hours) with contingency, before finishing
UST-2.3.4. Subtracting its 0.5–1 day allocation leaves 6–11 base days; the pending
epic integration and documentation still belong to that remainder.

### 13.8 pourOver acceptance and next integration steps

The implementation merged in #40/#41 satisfies the following tested contract:
- Basic GET /api/messages/sync?after=<RFC3339>&after_id=<uuid>: 200 JSON array,
  oldest timestamp/UUID first, at most 500 per page, X-Has-More when more remain;
  fields id, sender_id, username, sender_kind, text_content, created_at. Equal
  timestamps across pages return each message once. Accept an unencoded +00:00
  decoded as a space; exactly 500 may signal more followed by 200 [].
- Basic POST /api/messages with Idempotency-Key: pourover-reply-<original id>
  and text_content body: any 2xx succeeds, same key/body replays the identical
  response with one message, changed body returns 409. Concurrent duplicates,
  restart durability, retention boundaries and failed writes require tests.
- Bots may post in the lounge, replies use plain @username text, and Basic stays
  restricted to GET sync and POST send. The example polls every 3 seconds,
  persists its cursor, ignores its own sender_kind/sender_id and honors 429/503
  Retry-After. These endpoints are implemented, with Basic disabled until authorized rollout.

#34–#46 are owner-merged into their declared parents. Identity and message API
are in release/r2; #44 synced that release into epic 2.5, #45 added combined
acceptance and #46 added release readiness. Epic 2.5 is at b9bfc99. Next: owner
merge its documentation fold, then epic 2.5 → release/r2. Only afterwards open
release/r2 → main as a DRAFT for owner/Claude review. No deployment, live service,
credential or DNS change is included in these development steps.
Before the authorized pilot, owner checks include reader visibility of uid and
the bot group, and the cellar reverse proxy passing Authorization to /api/*
unchanged without Basic-to-SSO interception. Basic remains off until integration
and explicit pilot authorization. Preserve schema/history on disable or rollback.

### 13.9 Integrated message API (epic 2.4, 2026-10-21)

Owner-merged epic commit 6f98957 includes #31, #39, #40 and #41. Human OIDC
and optional group-gated bot Basic use the shared message service. Every Basic
request rechecks verified LDAPS credentials and group membership; Basic grants
only exact GET sync and POST send, never WebSocket tickets, push or media.
Both routes share bot ingress/API budgets. The default sync alias is registered
once; a distinct configured alias retains human access and the same bot gate.

| Server setting | Default | Integrated behavior |
|---|---|---|
| `MESSAGE_SEND_ENDPOINT` | `/api/messages` | Exact POST path; reserved/invalid paths rejected |
| `IDEMPOTENCY_RETENTION` | `168h` | Range 168h–8760h; replay guarantee ends at expiry |
| `SYNC_ENDPOINT` | `/api/messages/sync` | Configured sync alias; default alias retained; `MESSAGES_SYNC_ENDPOINT` is the fallback env name |
| `BOT_BASIC_AUTH_ENABLED` | `false` | Bot message routes implemented; enable only in authorized rollout (or synthetic scratch verification) |
| `API_RATE_PER_MINUTE` | `120` | Must be at least 30 when bots are enabled; bot key includes principal kind/ID |
| `API_RATE_BURST` | `30` | Per-principal API burst shared across send/sync |
| `GLOBAL_RATE_PER_MINUTE` | `6000` | Must be at least 60 when bots are enabled; shared ingress must allow 3-second polling |
| `GLOBAL_RATE_BURST` | `200` | Process ingress burst; bot authentication also has a shared pre-auth budget |

The LDAP, CA, reader password file, namespace, timeout, concurrency and trusted
proxy settings in §13.4 remain required as documented. No client secret or local
auth token is introduced. `.env.example` and Compose wire the new server settings.

**Send and durability.** POST accepts only `{"text_content":"…"}` with a required
`Idempotency-Key` (1–255 printable ASCII characters). Unknown fields, including
`channel_id`, return 400; pourOver must keep `MEOWGRAM_CHANNEL` empty until R2.1.
Sender identity comes from verified auth. The shared service trims text, enforces
the 4,000-rune limit and shares kind-qualified HTTP/WebSocket write budgets.
CORS allows Idempotency-Key for configured human web origins.

A transaction locks by sender kind/ID/key and commits the message with its exact
201 JSON response. Fingerprinting uses decoded text before trimming. Same key
and same text replay identical response bytes; changed text returns 409. Replays
reauthenticate and consume API budget but not a second write budget, message,
broadcast or push trigger. Persistence failure publishes nothing. A durable send
still returns 201 if the hub stops after commit; sync recovers missed live delivery.
This is not an exactly-once network-delivery guarantee.

Migration 000006 adds message_idempotency with a message FK ON DELETE CASCADE
(corrected before merge/deployment), so user deletion can cascade through messages
and their keys. Its down migration preserves data. Up/down/up, direct repeated up,
partial application and legacy-row preservation have regression coverage. Each
successful new send or replay deletes at most 100 expired keys in that same
transaction, using FOR UPDATE SKIP LOCKED. Cleanup preserves messages and active
keys. Expired keys may create a new message if reused; do not assume indefinite
retry deduplication. Migration 000005 also retains its non-destructive down.

**Sync and backoff.** GET returns a JSON array oldest-first by timestamp/UUID,
maximum 500 rows, including id, sender_id, username, sender_kind, text_content and
created_at. Every page rechecks bot authorization. Equal timestamps across pages
are preserved without duplicates; unencoded +00:00 offsets parse; a full 500-row
page may advertise X-Has-More followed by 200 []. Responses are no-store.
429 carries integer Retry-After >=1; unavailable directory/storage returns 503
with Retry-After. Stored SenderKind reaches live broadcasts and history.

**Example.** `server/examples/lounge-bot` uses Go's standard library, HTTPS and
system roots; redirects are rejected. Its README lists example-only MEOWGRAM_*
variables for URLs, login uid, private password file, principal ID and durable
state file. One instance per account/state polls every three seconds, persists
cursor and pending exact reply body/key before send, drains pending sends on
restart, honors 429/503 Retry-After and backs off on transport failures. It ignores
own messages by sender_kind plus sender_id, not username. Missing state starts
at the Unix epoch and processes existing history. Replies are plain @username
text. Pending sends older than 168h stop for manual reconciliation.

Evidence and boundaries: see the [epic fold log](docs/releases/release-2/log/2026-10-21-epic-2.4-fold.md)
and [verification matrix](docs/releases/release-2/verification-matrix.md). Handler,
repository, example, Flutter and separate LLDAP tests establish component behavior.
Combined real-server/real-LDAP acceptance is now complete in owner-merged #45;
§14.1 records the integrated verification. Live rollout remains owner-only.

## 14. R2 release readiness and GHCR rollout (2026-10-22)

UST-2.5.1 is owner-merged in #45: the real server binary, PostgreSQL 16 and
LLDAP 0.6.3 over LDAPS pass the combined API acceptance harness. R2 remains
API-only; channels are R2.1 planning and media is deferred to R3.

Production Compose now pulls versioned GHCR server/web images using required
MEOWGRAM_VERSION (example 0.3.3, must match a published tag). Build sections live
in the explicit docker-compose.build.yml local-dev override. No latest tag is
used or published by release.yml. Client version is 2.0.0+4; the owner release tag
must be v2.0.0. workflow_dispatch builds packages without publishing. Neither
verify.compose.yml nor api-acceptance.compose.yml changed.

The [owner rollout procedure](docs/releases/release-2/rollout.md) is part of this
runbook and contains the exact cellar commands, in order: quiesce writers;
run db_backup.sh; copy the completed dump off-node; restore that REAL dump into
a network-isolated throwaway PostgreSQL and compare counts; tag current image
IDs as local pre-r2; pull/up with Basic false; smoke health/OIDC/history/phone/web;
record actual pulled digests. The synthetic verify_restore.sh drill is not proof
of the production dump. The deployment record remains explicitly unfilled.

**Rollback correction:** v1.1.0 cannot start with schema version 6: golang-migrate
reports missing version-6 migration files. Merely disabling Basic and reverting
images is NOT a rollback. Recovery A stops writers, verifies zero bot messages
and clean version 6, then runs UPDATE schema_migrations SET version=4, dirty=false
before selecting the local pre-r2 images with docker-compose.rollback.yml. Keep
all tables/columns and human/idempotency rows. The old binary can start after
that reset even with bot rows, but its history/sync fails on NULL sender_id;
therefore this path is forbidden once any bot message exists. The actual
v1.1.0 binary (tag commit 4aa9319) is tested, not assumed to match cellar's image.
Rolling forward re-applies 000005/000006 and preserves rows. Recovery B restores
the verified pre-upgrade backup with the previous image and loses ALL changes
since the backup. See the linked procedure for guarded SQL and restore commands.

Bot enablement is a separate owner-authorized step after the timed
[owner checks](docs/releases/release-2/owner-checks.md). The rollout procedure
lists reader secret/CA file mounts, trusted proxy CIDRs, directory configuration
and the pourOver/example pilot with MEOWGRAM_CHANNEL empty. Stop the pilot by
stopping its process, retaining state, disabling Basic and recreating the current
server. No schema or image rollback is required to stop it.

R2.1 follow-up (recorded only): the owner must decide whether binaries may start
with a database ahead of their migration files and what compatibility guarantees
that requires. R2 does not implement a startup-version bypass. Image-inspection,
rollback and release-workflow evidence belongs in the UST-2.5.2 story log; no
live changes, package visibility change or release publication was performed.

| Deployment setting | Default/example | Meaning |
|---|---|---|
| MEOWGRAM_VERSION | required; example 0.3.3 | Compose-only version for both GHCR images; must match a published image tag. Not a Go server setting. |


### 14.1 Epic 2.5 verification folded from story logs

Owner merges #44 (parent sync), #45 (UST-2.5.1) and #46 (UST-2.5.2) produce
b9bfc99 on test/r2-epic-2.5-verification. This fold consolidates those decisions;
it changes no application, migration, Compose or workflow behavior.

The api-acceptance CI job builds the actual server binary and combines it with
PostgreSQL 16, digest-pinned LLDAP 0.6.3 over verified LDAPS, and a synthetic
OIDC/JWKS issuer and HTTPS proxy. Fifteen subchecks exercise wrong password 401,
nonmember 403, human OIDC HTTP send/sync and WebSocket send, bot send 201/live
sender kind, identical replay with one row, changed-body 409, bot sync kind,
channel_id 400, Basic route isolation, immediate membership revocation, burst
429 with integer Retry-After, directory-down 503 with Retry-After, human
independence during outage, and clean startup migrations. The fixture is isolated,
uses generated credentials/certificates and publishes no host ports. Flutter
regressions establish the Bot peer label, kind-aware identity and cache behavior;
physical-device notification delivery remains an owner check.

The rollback CI job builds the actual v1.1.0 source and current server, each with
its own migrations. Five subchecks establish version-6 startup rejection, the
human-only version-reset recovery, forward reapplication with retained rows,
old history failure with a bot row, and full pre-upgrade backup restore with
loss of post-backup messages. Disabling bots is not an old-image rollback.
The guarded commands and restrictions in §14 and rollout.md remain authoritative.

Generic Go runs deliberately skip TestLLDAP, TestAPIEndToEnd and
TestReleaseRollback when their dedicated fixtures are absent. Their dedicated
provider, acceptance and rollback harnesses must pass separately; never include
those skips in the generic pass count. verification-matrix.md maps each required
check to its command, result and date. Fresh fold evidence is recorded in
[the epic 2.5 fold log](docs/releases/release-2/log/2026-10-22-epic-2.5-fold.md).

UST-2.5.2's historical [release dispatch](https://github.com/purrMonster/meowGram/actions/runs/39785349125)
passed all seven applicable verification/build jobs, including both multi-arch
images and Android/Windows/Apple packages. Publication was intentionally skipped.
The [image inspection](docs/releases/release-2/image-inspection.md) records the
local amd64 candidates, complete layer/history/config inspection and its limits;
these are not deployed GHCR digests. No image or tag was published by that run.

Completed gates: the owner merged #47 (doc-fold), #48 (epic → release) and
#49 (release → main). The annotated v2.0.0 tag was published with owner approval
at main commit be15cec6ceed2cb4a21b69cfe5e4548d2bfd818c. Publication evidence is
recorded below. Cellar package access, real-dump verification, deployment and the
pourOver pilot remain separate owner steps, all still NOT RUN. Basic stays false.
R2.1 channels/startup compatibility policy remain planning; R3 media stays deferred.

### 14.2 R2 publication verified (2026-10-23 IST)

[Release workflow 39834547253](https://github.com/purrMonster/meowGram/actions/runs/39834547253)
completed all eight jobs successfully: version, verify, server image, web image,
Android, Windows, Apple and release. The tag matches pubspec 2.0.0+4. The verify
job ran Go, PostgreSQL, restore, Flutter and web checks; this is CI evidence,
not a new local UTC/IST run. The earlier two-timezone evidence remains in the
verification matrix and release PR #49.

Both GHCR images were published for linux/amd64 and linux/arm64. Registry
inspection matched the image job logs. These are multi-platform index digests,
not local image IDs or proof of which image cellar runs:

| Image | Published index digest |
|---|---|
| ghcr.io/purrmonster/meowgram-server:2.0.0 | `sha256:cca1dab2a7e54f8274cbf28d14a2632aab8cfa9aaa59ac1287b591373eae9010` |
| ghcr.io/purrmonster/meowgram-web:2.0.0 | `sha256:fef3726e421410225266539f0242ab777ecdd4374f2f697776571bf3d1125251` |

The GitHub Release for v2.0.0 is still **draft**, with four uploaded installers
(APK, Windows EXE, unsigned macOS DMG and unsigned iOS IPA) and SHA256SUMS.txt.
All four downloaded files matched the checksum file. This verifies download
integrity, not installation on physical devices. The successful tag-triggered
Android job used the release-signing path; Apple packages retain their documented
unsigned/re-signing requirements. Publishing the draft is a separate owner action.

Next: follow [rollout.md](docs/releases/release-2/rollout.md) in order: verify
cellar's package access; back up/copy off-node/restore-check the real dump;
preserve pre-r2 image IDs; pull version 2.0.0; smoke-test human messaging; record
the pulled digests. Keep BOT_BASIC_AUTH_ENABLED=false until the separate bot
checks and pilot are authorized. The schema-version rollback restrictions in
§14 still apply; an old-image redeploy alone is not recovery.

## 15. R2.1 parked for the house move (2026-10-28 IST)

> Closed: #58 to #61 were merged on 28 October, and work went on as v3 (section 16).

Owner's instruction: freeze before the 1 November move; afterwards purrBrews work is
weekly only. Recorded by Claude from the remote branches and open PRs; no code
changed and nothing merged.

R2.1 is **in progress, parked**, not abandoned. Every branch is pushed. State:

| Branch | Ahead of `main` | PR | State |
|---|---:|---|---|
| `release/r2.1` | 4 | — | integration branch |
| `feat/r2.1-epic-1-channels` | 11 | — | epic; collects #56 (schema) |
| `feat/ust-2.1.1.3-conversations` | 17 | #58 → epic 1 | open, awaiting owner review |
| `feat/ust-2.1.1.4-message-api` | 28 | #59 → epic 1 | open, awaiting owner review; stacked on #58 |
| `feat/r2.1-epic-4-ntfy` | 4 | — | epic; collects #57 (ntfy contract) |
| `test/r2.1-verification-scaffold` | 3 | #60 → `test/r2.1-epic-5-verification` | open, awaiting owner review |
| `docs/archive-integration-notes` | 1 | #61 → `main` | open, awaiting owner review |
| `feat/ust-2.1.1.2-schema`, `docs/ust-2.1.4.1-ntfy-contract` | — | merged into their epics | can be deleted by the owner |
| `rescue/docs/ust-2.1.0-immich-contract`, `rescue/feat/tabbytally-review-integration` | 2, 6 | — | older rescue branches, kept |

The R2 rollout to the fleet (§14.2 "Next") is unchanged and also waits for after the
move. The v2.0.0 GitHub Release is still a draft.

**Where we stopped / next step:** owner reviews #58, then #59 (stacked on it), in
the first weekly slot after the move; #60 and #61 are independent.

## 16. v3: groups, media, alerts and new look (2026-12-24)

**What:** the rest of R2.1 (scoped sockets, member push, client groups), photos and
videos through Immich, iPhone alerts through ntfy.sh, and a redesigned client. One
branch, one pull request, version 3.0.0+5. Overview:
[docs/releases/release-3](docs/releases/release-3/README.md).

**Schema:** 6 to 10, additive, applied at start. 2.0.0 refuses to start on it.
`deploy/scripts/return_to_2.0.0.sql` brings the version back while no group has a
message; afterwards only the backup helps.

**Evidence:** client analysis clean and 165 tests; all server suites with the race
detector in UTC and Asia/Kolkata; verify-r21-contracts, verify-ntfy,
verify-legacy-decoder, verify-rollback, verify-bot-auth and verify-api-acceptance;
and three people in Chromium through groups, photos, videos and an upgrade from the
real 2.0.0 web app. [Matrix](docs/releases/release-2.1/verification-matrix.md).

**PostgreSQL 18.7** (what the fleet runs; the tests here use 16): the server suites and
`return_to_2.0.0.sql` pass on it too.

**Fixed on the way:** the web server allowed browsers to keep an old app after an
update; the web app ignored the iPhone's notch and home indicator; the design page
`roadmap.html` contained the real domain (it remains in the history).

**Not checked:** real Immich, a real iPhone, delivery by ntfy.sh and Apple, the
fleet. All are in the [rollout](docs/releases/release-3/rollout.md).

**Where we stopped / next step:** the owner reviews and merges, tags `v3.0.0`, adds
the settings and secrets to the fleet repository, and follows the rollout.

## 17. 3.2: bots write to one person (2026-12-28)

**What:** `POST /api/messages` takes `recipient` (a person's Authelia `sub`) from a
bot. The server finds or opens the private chat of exactly those two and stores the
message, in one transaction. Contract, answers and rules:
[bots writing to one person](docs/releases/release-3/bot-private-chats.md). No new
route, setting or client change.

**Why:** tabbyTally's bot sends each person their own reminders. Before, a person had
to make a chat with the bot first.

**Decided:** after the person leaves or removes the bot, the bot is refused and only
the person can start again. Remembering that needs a record, so there is a migration:
12 adds `bot_direct_chats`. Unknown and departed people get the same
`403 recipient_unavailable`, a code of its own so that a bot can tell it from its own
account being refused.

**Schema:** 11 to 12, additive, applied at start. 3.1.0 refuses to start on it, so the
way back from 3.2.0 is the backup taken before the upgrade.

**Evidence:** the server suites against PostgreSQL 16, with races between first
messages, repeated keys and a person starting the same chat. The real-server,
LDAPS and upgrade checks run in CI on the pull request.

**Not checked:** the fleet, and tabbyTally itself.

**Where we stopped / next step:** the owner merges and tags `v3.2.0`; then the fleet
pin moves to it.

## 18. 3.2.1: why a bot was refused, in the log (2026-12-28)

**What:** the log line `bot authentication rejected` gets a `cause` and a fixed `hint` where the
directory can tell: `user_not_visible`, `password_rejected`, `identity_changed` (401) and
`reader_rejected` (503). The answer to the bot doesn't change: same status, same body, no cause.
No new setting, route, schema or client change. Table in the README, "How bots sign in".

**Why:** on the fleet's first bot sign-in (2026-12-28) every request logged
`reason=invalid_credentials`, which covers a wrong password, a missing account and a reader that
can't see other accounts. LLDAP answers a reader outside `lldap_strict_readonly` with its own entry
only (lldap `crates/access-control`, `get_user_restricted_lister_handler`), so a working bot looks
like an unknown one. A reader with a wrong password used to read `directory_unavailable`, the same
as LLDAP being down.

**Decided:** only fixed words in the log, never the username, a DN or LLDAP's own message. Outages
(dial, TLS, timeouts) keep no cause.

**Evidence:** `go test ./...` in `server/`: all packages pass, with new tests that each cause is set,
that the public sentinel still matches, and that the client never sees it.

**Not checked:** `flutter test` (no client change, the version line only); the fleet.

**Where we stopped / next step:** never tagged as 3.2.1; it ships in 0.3.3 (§20).

## 19. The redesign: chats first, cats, coloured light (2026-12-29)

**What:** a new look for the client; no change to the server, routes, settings or schema. The
rules are in [the design notes](docs/releases/release-3/design.md).

- On phones the app opens on the list of chats. A chat opens over it and Back returns. The drawer
  is gone. A window at least 800 px wide still shows both.
- The list shows each chat's last message, read from the cache on the device
  (`AccountStore.latestMessages`), so it works offline.
- Every person and bot is a cat with its own coat (`theme/cats.dart`). It colours their messages
  and the light behind the chat. Coats come from the user id, not from the server. In a household
  of up to eight, no two are alike.
- The light can be changed per chat, in its settings. It is stored on the device only
  (key `l:<conversation>`) and removed with the group.
- "general-lounge" is now called "The lounge" in the app. The API is unchanged.

**Decided:**

- A chat on a phone counts as read only once it is opened. Before, opening the app opened the
  lounge and marked it read.
- "N cats here now" is on the lounge's card only while the lounge is the connected chat. The
  server reports presence for one conversation at a time.
- The Home Screen web app now uses the `default` status bar instead of `black-translucent`, whose
  clock is always white. iOS reads this tag when the app is added to the Home Screen. Apps added
  earlier keep the white clock, so `ClockStrip` puts violet behind it in light mode. Adding the app
  again gives the new bar, but is a new install: sign in and turn on alerts once more.
- Fonts: Figtree and Gabarito (both SIL OFL) replace Plus Jakarta Sans.

**Evidence:** `flutter analyze` clean, `flutter test` 188 passed, `go test ./...` passed without a
database. The web build was tried in Chromium against a fake server.

**Not checked:** a real iPhone: the clock, the keyboard, and how smooth the blurred bars are on
older ones.

**Where we stopped / next step:** merged as PR 85; it ships in 0.3.3 (§20).

## 20. Versions restart at 0.3.3 (2026-12-29)

**What:** the release after 3.2.0 is 0.3.3, not 3.2.1, and the older releases are renamed to match
(owner, 2026-12-29). 0.3.3 holds the redesign (§19), the refused-bot log cause (§18) and the iPhone
tap fix (PR 84). No schema change since 3.2.0 (still 12).

**New names** (`X.Y.Z` became `0.X.Y`). Text written before today, here and in `docs/`, uses the
first name; this table translates it.

| First released as | Build | Now | Commit |
|---|---|---|---|
| 1.0.0 | 1 | 0.1.0 | never tagged |
| 1.0.1 | 2 | 0.1.0 | never tagged |
| 1.1.0 | 3 | 0.1.1 | `6269dcd` |
| 2.0.0 | 4 | 0.2.0 | `be15cec` |
| 3.0.0 | 5 | 0.3.0-rc.1 | `1f30125` |
| 3.0.1 | 6 | 0.3.0 | `a8c498f` |
| 3.1.0 | 7 | 0.3.1 | `447c4cb` |
| 3.2.0 | 8 | 0.3.2 | `24ef8ac` |
| 3.2.1 | 9 | none | never tagged; its changes are in 0.3.3 |
| 0.3.3 | 10 | 0.3.3 | first release under the new scheme |

3.0.0 and 3.0.1 would both be 0.3.0. The later one has it, because it carries the security updates.

**Good to know:**

- The renamed images are byte for byte the same, with the same digests, so a pin by digest keeps
  working. The apps inside them and the renamed installers still show their first number.
- The build number (after `+` in `pubspec.yaml`) keeps counting up. Android compares only that, so
  0.3.3+10 installs over 3.2.0+8.
- The rollback and old-client tests now find the old releases by commit, not by tag.
- The database check uses the schema number, not the app version. Nothing in the server or the app
  compares versions.
- To Dependabot 3.2.0 is newer than 0.3.3. Once the old image names are gone it has nothing to
  offer; until then, don't merge a fleet PR that moves meowGram back to 3.x.

**Not checked:** installing 0.3.3 over an older app on a real device.

**Where we stopped / next step:** `v0.3.3` is tagged and its images are on GHCR. The rename is left:
the owner pushes the new tags (GitHub refuses that from a workflow, because the old commits hold other
workflow files), then starts the workflow "Rename old versions", first as a plan and then with the box
ticked. After that, delete `rename-versions.yml` and `deploy/scripts/rename_versions.py`.

## 21. Smoother on iPhones (2026-12-31)

**What:** the owner reported that the web app is laggy on iPhones, also before the redesign (§19).
In a browser every frame draws the whole page again, at three pixels to the point. Measured with the
real chat screen in Safari's engine (WebKitGTK 2.52, iPhone-sized, drawing on the processor):

| | Before the redesign | 0.3.3 | Now |
|---|---|---|---|
| Time for one frame while scrolling | 27 ms | 80 ms | 34 ms |
| Frames in about 2.5 s with the cursor waiting in the message box | 90 | 30 (all it could draw) | 5 |

- The iPhone cursor fades, which draws frames without a pause for as long as the message box is open.
  It now blinks without fading, on every platform (`cursorOpacityAnimates: false`).
- The light behind a page and the shadows of the bars are painted once and then copied (`StillPaint`
  in `glass.dart`, browsers only). That looks the same: no pixel is off by more than 4 of 255.
- `test/smooth_test.dart` checks these.

**The blur behind the floating bars** was most of what remained. The owner chose on 2026-12-31 to
remove it in phone browsers, where the bars are now nearly solid (93%). Computers and the installed
apps keep it. With the
blur, a frame while scrolling still took 67 ms.

**Not checked:** a real iPhone. The times above compare versions; they are not an iPhone's times.
