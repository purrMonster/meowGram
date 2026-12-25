package integration

import (
	"bytes"
	"crypto/rand"
	"crypto/rsa"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	jose "github.com/go-jose/go-jose/v4"
	"github.com/golang-jwt/jwt/v4"
	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

// v3Drill runs the real 2.0.0 and v3 programs, one at a time, on one scratch
// database. whiskers and felix share a group; luna is signed in but outside it.
type v3Drill struct {
	*testing.T
	key    *rsa.PrivateKey
	issuer string
	immich string
	keyFor string
	admin  string
}

const (
	v2Server, v2Migrations = "/current-server", "/current-migrations"
	v3Server, v3Migrations = "/v3-server", "/v3-migrations"
	returnScript           = "/return_to_2.0.0.sql"
	fullHistory            = "/api/messages/sync?after=1970-01-01T00:00:00Z"
)

func newV3Drill(t *testing.T) *v3Drill {
	t.Helper()
	if os.Getenv("MEOWGRAM_DISPOSABLE_ROLLBACK") != "1" {
		t.Skip("use the verify-rollback script: it supplies the real 2.0.0 program and a scratch PostgreSQL")
	}
	admin := os.Getenv("TEST_DATABASE_URL")
	if parsed, err := url.Parse(admin); err != nil || parsed.Hostname() != "db" || parsed.Path != "/verification" {
		t.Fatal("dedicated scratch db/verification required")
	}
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	issuer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(jose.JSONWebKeySet{Keys: []jose.JSONWebKey{{Key: &key.PublicKey, KeyID: "drill", Algorithm: "RS256", Use: "sig"}}})
	}))
	t.Cleanup(issuer.Close)
	immich := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			w.Header().Set("Content-Type", "image/webp")
			io.WriteString(w, "photo bytes")
			return
		}
		io.Copy(io.Discard, r.Body)
		w.WriteHeader(http.StatusCreated)
		fmt.Fprintf(w, `{"id":%q,"status":"created"}`, uuid.NewString())
	}))
	t.Cleanup(immich.Close)
	keyFile := filepath.Join(t.TempDir(), "immich-key")
	if err = os.WriteFile(keyFile, []byte("synthetic-key"), 0o600); err != nil {
		t.Fatal(err)
	}
	return &v3Drill{T: t, key: key, issuer: issuer.URL, immich: immich.URL, keyFor: keyFile, admin: admin}
}

// database creates an empty scratch database, or a copy of dump.
func (d *v3Drill) database(name, dump string) string {
	d.Helper()
	d.run("createdb", "--maintenance-db="+d.admin, name)
	target, _ := url.Parse(d.admin)
	target.Path = "/" + name
	if dump != "" {
		d.run("pg_restore", "--dbname="+target.String(), "--no-owner", "--exit-on-error", dump)
	}
	return target.String()
}

func (d *v3Drill) dump(database string) string {
	d.Helper()
	path := filepath.Join(d.TempDir(), "backup.dump")
	d.run("pg_dump", "--dbname="+database, "--format=custom", "--file="+path)
	return path
}

func (d *v3Drill) run(name string, args ...string) {
	d.Helper()
	if out, err := exec.Command(name, args...).CombinedOutput(); err != nil {
		d.Fatalf("%s: %v: %s", name, err, out)
	}
}

// goBack runs the owner's script exactly as documented.
func (d *v3Drill) goBack(database string) (string, bool) {
	out, err := exec.Command("psql", "--dbname="+database, "-v", "ON_ERROR_STOP=1", "-f", returnScript).CombinedOutput()
	return string(out), err == nil
}

func (d *v3Drill) exec(database, statement string) {
	d.Helper()
	d.run("psql", "--dbname="+database, "-v", "ON_ERROR_STOP=1", "-c", statement)
}

func (d *v3Drill) value(database, query string) string {
	d.Helper()
	db, err := sql.Open("pgx", database)
	if err != nil {
		d.Fatal(err)
	}
	defer db.Close()
	var value string
	if err = db.QueryRow(query).Scan(&value); err != nil {
		d.Fatal(err)
	}
	return value
}

func (d *v3Drill) command(binary, migrations, database, port string) *exec.Cmd {
	cmd := exec.Command(binary)
	cmd.Env = append(os.Environ(), "DATABASE_URL="+database, "MIGRATIONS_PATH="+migrations, "PORT="+port,
		"ENVIRONMENT=development", "APP_DOMAIN=localhost", "LOG_LEVEL=error",
		"AUTHELIA_ISSUER="+d.issuer, "AUTHELIA_JWKS_URL="+d.issuer, "AUTHELIA_AUDIENCE=drill-api",
		"CORS_ORIGINS=http://127.0.0.1:"+port,
		"MEDIA_ENABLED=true", "IMMICH_API_URL="+d.immich+"/api", "IMMICH_API_KEY_FILE="+d.keyFor)
	return cmd
}

type drillServer struct {
	*v3Drill
	url  string
	stop func()
}

func (d *v3Drill) start(binary, migrations, database string) *drillServer {
	d.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		d.Fatal(err)
	}
	address := listener.Addr().String()
	listener.Close()
	_, port, _ := net.SplitHostPort(address)
	cmd := d.command(binary, migrations, database, port)
	if err = cmd.Start(); err != nil {
		d.Fatal(err)
	}
	stopped := false
	stop := func() {
		if !stopped {
			stopped = true
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			// PostgreSQL notices the closed connections a moment later.
			for i := 0; i < 50 && d.value(d.admin, "SELECT count(*) FROM pg_stat_activity WHERE datname = '"+strings.TrimPrefix(mustParse(database).Path, "/")+"'") != "0"; i++ {
				time.Sleep(50 * time.Millisecond)
			}
		}
	}
	d.Cleanup(stop)
	for deadline := time.Now().Add(15 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		if response, err := http.Get("http://" + address + "/healthz"); err == nil {
			response.Body.Close()
			if response.StatusCode == http.StatusOK {
				return &drillServer{v3Drill: d, url: "http://" + address, stop: stop}
			}
		}
	}
	d.Fatal("server did not become healthy")
	return nil
}

func mustParse(raw string) *url.URL {
	u, err := url.Parse(raw)
	if err != nil {
		panic(err)
	}
	return u
}

// refusesToStart checks that a program stops on a schema it does not know.
func (d *v3Drill) refusesToStart(binary, migrations, database, reason string) {
	d.Helper()
	out, err := d.command(binary, migrations, database, "0").CombinedOutput()
	if err == nil || !bytes.Contains(out, []byte(reason)) {
		d.Fatalf("expected a refusal containing %q, got err=%v", reason, err)
	}
}

func (s *drillServer) call(user, method, path, contentType, body string) (int, string) {
	s.Helper()
	token := jwt.NewWithClaims(jwt.SigningMethodRS256, jwt.MapClaims{"iss": s.issuer, "aud": "drill-api", "sub": "sub-" + user, "preferred_username": user, "exp": time.Now().Add(time.Hour).Unix()})
	token.Header["kid"] = "drill"
	bearer, err := token.SignedString(s.key)
	if err != nil {
		s.Fatal(err)
	}
	request, _ := http.NewRequest(method, s.url+path, strings.NewReader(body))
	request.Header.Set("Authorization", "Bearer "+bearer)
	request.Header.Set("Content-Type", contentType)
	request.Header.Set("Idempotency-Key", uuid.NewString())
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		s.Fatal(err)
	}
	defer response.Body.Close()
	data, err := io.ReadAll(response.Body)
	if err != nil {
		s.Fatal(err)
	}
	return response.StatusCode, string(data)
}

func (s *drillServer) ok(user, method, path, body string) string {
	s.Helper()
	status, data := s.call(user, method, path, "application/json", body)
	if status/100 != 2 {
		s.Fatalf("%s %s: status %d: %s", method, path, status, data)
	}
	return data
}

func (s *drillServer) share(user, channel, caption string) string {
	s.Helper()
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	form.WriteField("upload_key", uuid.NewString())
	if channel != "" {
		form.WriteField("channel_id", channel)
	}
	form.WriteField("caption", caption)
	form.WriteField("created_at", time.Now().UTC().Format(time.RFC3339))
	part, _ := form.CreateFormFile("file", "cat.jpg")
	part.Write(append([]byte("\xff\xd8\xff\xe0"), bytes.Repeat([]byte("p"), 2000)...))
	form.Close()
	status, data := s.call(user, "POST", "/api/media", form.FormDataContentType(), body.String())
	if status != http.StatusCreated {
		s.Fatalf("share: status %d: %s", status, data)
	}
	var message struct {
		Media struct{ ID string }
	}
	if json.Unmarshal([]byte(data), &message) != nil || message.Media.ID == "" {
		s.Fatal("shared photo has no id")
	}
	return message.Media.ID
}

// drillSocket collects everything the 2.0.0 app would receive: it asks for a
// ticket without naming a chat and connects to /ws.
type drillSocket struct {
	*websocket.Conn
	frames chan string
	seen   string
}

func (s *drillServer) oldSocket(user string) *drillSocket {
	s.Helper()
	var ticket struct{ Ticket string }
	if json.Unmarshal([]byte(s.ok(user, "POST", "/api/ws-ticket", "")), &ticket) != nil || ticket.Ticket == "" {
		s.Fatal("missing ticket")
	}
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.url, "http")+"/ws?ticket="+url.QueryEscape(ticket.Ticket), http.Header{"Origin": []string{s.url}})
	if err != nil {
		s.Fatal(err)
	}
	s.Cleanup(func() { ws.Close() })
	socket := &drillSocket{Conn: ws, frames: make(chan string, 1000)}
	go func() {
		defer close(socket.frames)
		for {
			_, data, err := ws.ReadMessage()
			if err != nil {
				return
			}
			socket.frames <- string(data)
		}
	}()
	return socket
}

func (d *v3Drill) waitFor(socket *drillSocket, text string) {
	d.Helper()
	timeout := time.After(5 * time.Second)
	for !strings.Contains(socket.seen, text) {
		select {
		case frame, open := <-socket.frames:
			if !open {
				d.Fatalf("socket closed before %q", text)
			}
			socket.seen += frame
		case <-timeout:
			d.Fatalf("socket never received %q", text)
		}
	}
}

func (d *v3Drill) mustHave(what, data string, want ...string) {
	d.Helper()
	for _, text := range want {
		if !strings.Contains(data, text) {
			d.Fatalf("%s is missing %q", what, text)
		}
	}
}

func (d *v3Drill) mustNotHave(what, data string, forbidden ...string) {
	d.Helper()
	for _, text := range forbidden {
		if strings.Contains(data, text) {
			d.Fatalf("%s contains %q", what, text)
		}
	}
}

func (s *drillServer) group(owner, name string, members ...string) string {
	s.Helper()
	refs := make([]string, len(members))
	for i, m := range members {
		refs[i] = fmt.Sprintf(`{"kind":"human","id":"sub-%s"}`, m)
	}
	var created struct {
		ID string `json:"channel_id"`
	}
	data := s.ok(owner, "POST", "/api/conversations", fmt.Sprintf(`{"name":%q,"members":[%s]}`, name, strings.Join(refs, ",")))
	if json.Unmarshal([]byte(data), &created) != nil || created.ID == "" {
		s.Fatal("group has no id")
	}
	return created.ID
}

// signIn makes the three people known to the server, as their first visit does.
func (s *drillServer) signIn(message string) {
	s.Helper()
	for _, user := range []string{"whiskers", "felix", "luna"} {
		s.ok(user, "POST", "/api/ws-ticket", "")
		s.oldSocket(user).Close()
	}
	s.ok("whiskers", "POST", "/api/messages", fmt.Sprintf(`{"text_content":%q}`, message))
}

// TestV200Privacy: a phone still on 2.0.0 keeps the lounge after the upgrade and
// never receives anything from a group, whether or not its owner is a member.
func TestV200Privacy(t *testing.T) {
	d := newV3Drill(t)
	database := d.database("v3_privacy", "")
	old := d.start(v2Server, v2Migrations, database)
	old.signIn("lounge before upgrade")
	old.stop()

	s := d.start(v3Server, v3Migrations, database)
	people := []string{"whiskers", "felix", "luna"}
	sockets := map[string]*drillSocket{}
	for _, user := range people {
		sockets[user] = s.oldSocket(user)
		s.waitFor(sockets[user], "lounge before upgrade")
	}
	group := s.group("whiskers", "secret group name", "felix")
	s.ok("whiskers", "POST", "/api/messages", fmt.Sprintf(`{"text_content":"secret group text","channel_id":%q}`, group))
	photo := s.share("whiskers", group, "secret group caption")
	// The app on 2.0.0 sends plain text over its socket.
	if err := sockets["felix"].WriteMessage(websocket.TextMessage, []byte("lounge from the old app")); err != nil {
		t.Fatal(err)
	}
	loungePhoto := s.share("luna", "", "lounge caption")
	s.ok("luna", "POST", "/api/messages", `{"text_content":"lounge at the end"}`)

	secrets := []string{"secret", group, photo}
	for _, user := range people {
		s.waitFor(sockets[user], "lounge at the end")
		s.mustHave(user+"'s old live chat", sockets[user].seen, "lounge from the old app", "Photo: lounge caption")
		s.mustNotHave(user+"'s old live chat", sockets[user].seen, secrets...)

		history := s.ok(user, "GET", fullHistory, "")
		s.mustHave(user+"'s old history", history, "lounge before upgrade", "lounge from the old app", "Photo: lounge caption", "lounge at the end")
		s.mustNotHave(user+"'s old history", history, secrets...)

		reconnected := s.oldSocket(user)
		s.waitFor(reconnected, "lounge at the end")
		s.mustNotHave(user+"'s recent messages", reconnected.seen, secrets...)
	}

	// The group works for its members, and only for them.
	for _, user := range []string{"whiskers", "felix"} {
		s.mustHave("group history", s.ok(user, "GET", fullHistory+"&channel_id="+group, ""), "secret group text", "secret group caption")
		s.ok(user, "GET", "/api/media/"+photo+"/preview", "")
	}
	for path, want := range map[string]int{
		fullHistory + "&channel_id=" + group:       http.StatusForbidden,
		"/api/conversations/" + group + "/members": http.StatusForbidden,
		"/api/media/" + photo + "/preview":         http.StatusNotFound,
		"/api/media/" + photo + "/original":        http.StatusNotFound,
		"/api/media/" + loungePhoto + "/preview":   http.StatusOK,
	} {
		if status, data := s.call("luna", "GET", path, "application/json", ""); status != want || strings.Contains(data, "secret") {
			t.Fatalf("luna GET %s: status %d, want %d", path, status, want)
		}
	}
	s.mustNotHave("luna's list of chats", s.ok("luna", "GET", "/api/conversations", ""), secrets...)
}

// TestV3Return: going back to 2.0.0 keeps the lounge while no group has a
// message, is refused after that, and then only the backup leads back.
func TestV3Return(t *testing.T) {
	d := newV3Drill(t)
	database := d.database("v3_return", "")
	old := d.start(v2Server, v2Migrations, database)
	old.signIn("before upgrade")
	old.stop()
	backup := d.dump(database)
	version := func(want string) {
		t.Helper()
		if got := d.value(database, "SELECT version::text || CASE WHEN dirty THEN ' dirty' ELSE '' END FROM schema_migrations"); got != want {
			t.Fatalf("schema %s, want %s", got, want)
		}
	}

	s := d.start(v3Server, v3Migrations, database)
	version("10")
	group := s.group("whiskers", "Trip", "felix")
	s.ok("felix", "PUT", "/api/conversations/lounge/mute", `{"muted":true}`)
	s.share("whiskers", "", "lounge photo")
	if out, ok := d.goBack(database); ok || !strings.Contains(out, "still connected") {
		t.Fatalf("return while the server runs: %s", out)
	}
	s.stop()

	d.refusesToStart(v2Server, v2Migrations, database, "no migration found for version 10")
	version("10")

	// No group message yet: 2.0.0 runs again and keeps everything.
	if out, ok := d.goBack(database); !ok {
		t.Fatalf("return without group messages: %s", out)
	}
	version("6")
	old = d.start(v2Server, v2Migrations, database)
	d.mustHave("2.0.0 history", old.ok("luna", "GET", fullHistory, ""), "before upgrade", "Photo: lounge photo")
	old.ok("luna", "POST", "/api/messages", `{"text_content":"sent on 2.0.0 again"}`)
	socket := old.oldSocket("felix")
	d.waitFor(socket, "sent on 2.0.0 again")
	old.stop()

	// Forward again: nothing is lost, the group included.
	s = d.start(v3Server, v3Migrations, database)
	version("10")
	history := s.ok("whiskers", "GET", fullHistory, "")
	d.mustHave("v3 history", history, "before upgrade", "sent on 2.0.0 again", `"media":`)
	d.mustHave("v3 chats", s.ok("felix", "GET", "/api/conversations", ""), group)
	s.ok("felix", "POST", "/api/messages", fmt.Sprintf(`{"text_content":"private words","channel_id":%q}`, group))
	s.stop()

	// The first group message closes that way back.
	if out, ok := d.goBack(database); ok || !strings.Contains(out, "a group has messages") {
		t.Fatalf("return with a group message: %s", out)
	}
	version("10")
	d.exec(database, "UPDATE schema_migrations SET dirty = true")
	if out, ok := d.goBack(database); ok || !strings.Contains(out, "not a clean v3 database") {
		t.Fatalf("return from a dirty schema: %s", out)
	}
	d.refusesToStart(v3Server, v3Migrations, database, "Dirty")
	d.exec(database, "UPDATE schema_migrations SET dirty = false, version = 11")
	d.refusesToStart(v3Server, v3Migrations, database, "no migration found for version 11")
	d.exec(database, "UPDATE schema_migrations SET version = 10")

	// Why it is refused: forced back on a copy, 2.0.0 shows the group to luna.
	forced := d.database("v3_forced", d.dump(database))
	d.exec(forced, "UPDATE schema_migrations SET version = 6")
	old = d.start(v2Server, v2Migrations, forced)
	d.mustHave("forced 2.0.0 history", old.ok("luna", "GET", fullHistory, ""), "private words")
	old.stop()

	// The backup leads back, without anything sent after it.
	restored := d.database("v3_restored", backup)
	old = d.start(v2Server, v2Migrations, restored)
	history = old.ok("luna", "GET", fullHistory, "")
	d.mustHave("restored history", history, "before upgrade")
	d.mustNotHave("restored history", history, "private words", "sent on 2.0.0 again", "lounge photo")
	old.ok("luna", "POST", "/api/messages", `{"text_content":"after the restore"}`)
	d.mustHave("restored history", old.ok("felix", "GET", fullHistory, ""), "after the restore")
}
