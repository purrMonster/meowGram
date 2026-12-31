package webpush

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/crypto/hkdf"

	"meowgram/server/internal/chat"
	"meowgram/server/internal/repository"
)

type people []string

func (p people) AlertPeople(context.Context, *string, string) ([]string, error) { return p, nil }
func (p people) AlertPreview(_ context.Context, _ *string, _, sub string) (repository.AlertPreview, bool, error) {
	return repository.AlertPreview{Sender: "Mochi", Chat: "Nap club", Text: "for " + sub}, slices.Contains(p, sub), nil
}

type browser struct {
	private *ecdh.PrivateKey
	secret  []byte
}

func newBrowser(t *testing.T) browser {
	t.Helper()
	key, err := ecdh.P256().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	secret := make([]byte, 16)
	_, _ = rand.Read(secret)
	return browser{key, secret}
}

func (b browser) subscription(endpoint string) Subscription {
	return Subscription{Endpoint: endpoint,
		P256dh: base64.RawURLEncoding.EncodeToString(b.private.PublicKey().Bytes()),
		Auth:   base64.RawURLEncoding.EncodeToString(b.secret)}
}

// decrypt is what the browser does with an aes128gcm body (RFC 8291 and 8188).
func (b browser) decrypt(t *testing.T, body []byte) []byte {
	t.Helper()
	salt, idLen := body[:16], int(body[20])
	server, err := ecdh.P256().NewPublicKey(body[21 : 21+idLen])
	if err != nil {
		t.Fatal(err)
	}
	shared, err := b.private.ECDH(server)
	if err != nil {
		t.Fatal(err)
	}
	read := func(secret, salt, info []byte, n int) []byte {
		out := make([]byte, n)
		if _, err := io.ReadFull(hkdf.New(sha256.New, secret, salt, info), out); err != nil {
			t.Fatal(err)
		}
		return out
	}
	info := append(append([]byte("WebPush: info\x00"), b.private.PublicKey().Bytes()...), server.Bytes()...)
	ikm := read(shared, b.secret, info, 32)
	cek := read(ikm, salt, []byte("Content-Encoding: aes128gcm\x00"), 16)
	nonce := read(ikm, salt, []byte("Content-Encoding: nonce\x00"), 12)
	block, _ := aes.NewCipher(cek)
	gcm, _ := cipher.NewGCM(block)
	plain, err := gcm.Open(nil, nonce, body[21+idLen:], nil)
	if err != nil {
		t.Fatal("the browser could not decrypt the alert:", err)
	}
	plain = bytes.TrimRight(plain, "\x00")
	return plain[:len(plain)-1] // the record delimiter
}

type store struct {
	mu        sync.Mutex
	devices   map[string][]Subscription
	forgotten []string
}

func (s *store) ForPerson(_ context.Context, sub string) ([]Subscription, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.devices[sub], nil
}
func (s *store) Forget(_ context.Context, endpoint string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.forgotten = append(s.forgotten, endpoint)
	return nil
}

type call struct {
	path    string
	headers http.Header
	body    []byte
}

func keyFile(t *testing.T) string {
	t.Helper()
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalECPrivateKey(key)
	path := filepath.Join(t.TempDir(), "vapid.pem")
	// openssl's default output carries an EC PARAMETERS block first.
	data := append([]byte("-----BEGIN EC PARAMETERS-----\nBggqhkjOPQMBBw==\n-----END EC PARAMETERS-----\n"),
		pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: der})...)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func setup(t *testing.T, recipients Recipients, devices *store, reply http.HandlerFunc) (*Service, *[]call, *httptest.Server) {
	t.Helper()
	var mu sync.Mutex
	calls := &[]call{}
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		mu.Lock()
		*calls = append(*calls, call{r.URL.Path, r.Header.Clone(), body})
		mu.Unlock()
		reply(w, r)
	}))
	t.Cleanup(server.Close)
	s, err := NewService(Config{KeyFile: keyFile(t), Subject: "mailto:barista@example.home.arpa", Timeout: time.Second}, recipients, devices)
	if err != nil {
		t.Fatal(err)
	}
	s.client = server.Client()
	s.client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	s.settle, s.retryDelay = 0, time.Millisecond
	host, _ := url.Parse(server.URL)
	s.allowed = func(u *url.URL) bool { return u.Host == host.Host }
	return s, calls, server
}

func TestAlertIsEncryptedForTheDeviceAndQuotesTheMessage(t *testing.T) {
	phone := newBrowser(t)
	devices := &store{}
	s, calls, server := setup(t, people{"cat"}, devices, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(201) })
	devices.devices = map[string][]Subscription{"cat": {phone.subscription(server.URL + "/phone")}}
	group := "8b5c1c1e-0000-4000-8000-000000000001"

	if err := s.PublishActivity(context.Background(), chat.PushActivity{ChannelID: &group}); err != nil {
		t.Fatal(err)
	}
	if len(*calls) != 1 {
		t.Fatalf("calls = %d", len(*calls))
	}
	got := (*calls)[0]
	if got.headers.Get("Content-Encoding") != "aes128gcm" || got.headers.Get("Urgency") != "high" || got.headers.Get("TTL") == "" {
		t.Fatalf("headers %v", got.headers)
	}
	if !strings.HasPrefix(got.headers.Get("Authorization"), "vapid t=") || !strings.Contains(got.headers.Get("Authorization"), "k="+s.PublicKey()) {
		t.Fatal("no VAPID signature with the server's public key")
	}
	if topic := got.headers.Get("Topic"); len(topic) == 0 || len(topic) > 32 {
		t.Fatalf("topic %q", topic)
	}
	if bytes.Contains(got.body, []byte(group)) || bytes.Contains(got.body, []byte("Mochi")) || bytes.Contains(got.body, []byte("for cat")) {
		t.Fatal("the push service could read the alert")
	}
	var payload Payload
	if err := json.Unmarshal(phone.decrypt(t, got.body), &payload); err != nil {
		t.Fatal(err)
	}
	if payload != (Payload{Title: "Mochi · Nap club", Body: "for cat", Chat: group}) {
		t.Fatalf("payload %+v", payload)
	}
}

func TestEachPersonGetsTheirOwnPreview(t *testing.T) {
	cat, dog := newBrowser(t), newBrowser(t)
	devices := &store{}
	s, calls, server := setup(t, people{"cat", "dog"}, devices, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(201) })
	devices.devices = map[string][]Subscription{
		"cat": {cat.subscription(server.URL + "/cat")}, "dog": {dog.subscription(server.URL + "/dog")},
	}
	if err := s.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
		t.Fatal(err)
	}
	for i, phone := range []browser{cat, dog} {
		var payload Payload
		_ = json.Unmarshal(phone.decrypt(t, (*calls)[i].body), &payload)
		if want := "for " + []string{"cat", "dog"}[i]; payload.Body != want {
			t.Fatalf("got %q want %q", payload.Body, want)
		}
	}
}

func TestPayloadWording(t *testing.T) {
	group := "8b5c1c1e-0000-4000-8000-000000000001"
	long := strings.Repeat("🐈", 600)
	for _, c := range []struct {
		channel *string
		preview repository.AlertPreview
		want    Payload
	}{
		{&group, repository.AlertPreview{Sender: "Mochi", Text: "dinner?"}, Payload{"Mochi", "dinner?", group}},
		{&group, repository.AlertPreview{Sender: "Mochi", Chat: "Nap club", Text: " two\n\nlines "}, Payload{"Mochi · Nap club", "two lines", group}},
		{nil, repository.AlertPreview{Sender: "Mochi", Text: "📷 Photo"}, Payload{"Mochi · Lounge", "📷 Photo", ""}},
		{&group, repository.AlertPreview{Sender: "Mochi", Text: long}, Payload{"Mochi", long[:4*(maxPreview-1)] + "…", group}},
		{&group, repository.AlertPreview{}, Payload{chat.PushTitle, chat.PushBody, group}},
	} {
		if got := payloadFor(c.channel, c.preview); got != c.want {
			t.Errorf("got %+v want %+v", got, c.want)
		}
	}
}

func TestLargestPayloadIsAccepted(t *testing.T) {
	phone := newBrowser(t)
	s, calls, server := setup(t, people{}, &store{}, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(201) })
	// 100 characters is the longest name; these take the most bytes in JSON.
	name := strings.Repeat("<", 100)
	group := "8b5c1c1e-0000-4000-8000-000000000001"
	message, _ := json.Marshal(payloadFor(&group, repository.AlertPreview{Sender: name, Chat: name, Text: strings.Repeat("<", 600)}))
	if _, _, err := s.post(context.Background(), phone.subscription(server.URL+"/phone"), message, "t"); err != nil || len(*calls) != 1 {
		t.Fatalf("err %v, calls %d", err, len(*calls))
	}
	if size := len((*calls)[0].body); size > 4096 {
		t.Fatalf("push services refuse bodies over 4096 bytes: %d", size)
	}
}

func TestLoungeAlertHasNoChat(t *testing.T) {
	phone := newBrowser(t)
	devices := &store{}
	s, calls, server := setup(t, people{"cat"}, devices, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(201) })
	devices.devices = map[string][]Subscription{"cat": {phone.subscription(server.URL + "/phone")}}
	if err := s.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
		t.Fatal(err)
	}
	var payload Payload
	_ = json.Unmarshal(phone.decrypt(t, (*calls)[0].body), &payload)
	if payload.Chat != "" {
		t.Fatalf("lounge payload %+v", payload)
	}
}

func TestGoneDevicesAreForgottenAndOthersStillAlerted(t *testing.T) {
	devices := &store{}
	s, calls, server := setup(t, people{"cat", "dog"}, devices, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/gone" {
			w.WriteHeader(http.StatusGone)
			return
		}
		w.WriteHeader(201)
	})
	devices.devices = map[string][]Subscription{
		"cat": {newBrowser(t).subscription(server.URL + "/gone")},
		"dog": {newBrowser(t).subscription(server.URL + "/fine")},
	}
	if err := s.PublishActivity(context.Background(), chat.PushActivity{}); err != nil {
		t.Fatal(err)
	}
	if len(*calls) != 2 || !slices.Equal(devices.forgotten, []string{server.URL + "/gone"}) {
		t.Fatalf("calls %d, forgotten %v", len(*calls), devices.forgotten)
	}
}

func TestBusyPushServiceIsRetriedThenReported(t *testing.T) {
	devices := &store{}
	s, calls, server := setup(t, people{"cat"}, devices, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	})
	devices.devices = map[string][]Subscription{"cat": {newBrowser(t).subscription(server.URL + "/phone")}}
	err := s.PublishActivity(context.Background(), chat.PushActivity{})
	if err != errDelivery || len(*calls) != maxAttempts {
		t.Fatalf("err %v, calls %d", err, len(*calls))
	}
	if strings.Contains(err.Error(), server.URL) {
		t.Fatal("the error names the endpoint")
	}
}

func TestNoAlertOnceReadOrForAnUnknownHost(t *testing.T) {
	devices := &store{}
	s, calls, server := setup(t, people{}, devices, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(201) })
	devices.devices = map[string][]Subscription{"cat": {newBrowser(t).subscription(server.URL + "/phone")}}
	_ = s.PublishActivity(context.Background(), chat.PushActivity{})
	if len(*calls) != 0 {
		t.Fatal("alerted someone with nothing unread")
	}
	s.recipients = people{"cat"}
	s.allowed = AllowedEndpoint // the test server isn't a push service
	_ = s.PublishActivity(context.Background(), chat.PushActivity{})
	if len(*calls) != 0 || len(devices.forgotten) != 1 {
		t.Fatalf("posted to an unknown host: calls %d", len(*calls))
	}
}

func TestEndpointsAreKnownPushServicesOnly(t *testing.T) {
	for raw, want := range map[string]bool{
		"https://web.push.apple.com/QGuQyavXutnMH4":            true,
		"https://fcm.googleapis.com/fcm/send/abc":              true,
		"https://updates.push.services.mozilla.com/wpush/v2/x": true,
		"https://wns2-par02p.notify.windows.com/w/?token=x":    true,
		"http://web.push.apple.com/x":                          false,
		"https://push.apple.com.example.org/x":                 false,
		"https://evil.example/x?.push.apple.com":               false,
		"https://.push.apple.com/x":                            false,
		"https://web.push.apple.com:8443/x":                    false,
		"https://user@web.push.apple.com/x":                    false,
		"https://192.168.1.11/x":                               false,
		"https://percolator/x":                                 false,
		"https://web.push.apple.com/a b":                       false,
	} {
		if ValidEndpoint(raw) != want {
			t.Errorf("%s: want %v", raw, want)
		}
	}
}

func TestKeysAndSubject(t *testing.T) {
	phone := newBrowser(t).subscription("")
	if !ValidKeys(phone.P256dh, phone.Auth) || !ValidKeys(phone.P256dh+"=", phone.Auth+"==") {
		t.Fatal("rejects a real subscription")
	}
	if ValidKeys(phone.Auth, phone.Auth) || ValidKeys(phone.P256dh, phone.P256dh) || ValidKeys("", "") {
		t.Fatal("accepts bad keys")
	}
	devices, recipients := &store{}, people{}
	for _, subject := range []string{"", "barista", "@x", "x@", "https://", "mailto:"} {
		if _, err := NewService(Config{KeyFile: keyFile(t), Subject: subject, Timeout: time.Second}, recipients, devices); err == nil {
			t.Errorf("subject %q accepted", subject)
		}
	}
	for _, subject := range []string{"barista@example.home.arpa", "mailto:barista@example.home.arpa", "https://meow.example.home.arpa"} {
		if _, err := NewService(Config{KeyFile: keyFile(t), Subject: subject, Timeout: time.Second}, recipients, devices); err != nil {
			t.Errorf("subject %q refused: %v", subject, err)
		}
	}
	bad := filepath.Join(t.TempDir(), "bad.pem")
	_ = os.WriteFile(bad, []byte("not a key"), 0o600)
	for _, path := range []string{bad, filepath.Join(t.TempDir(), "missing.pem")} {
		if _, err := NewService(Config{KeyFile: path, Subject: "a@b", Timeout: time.Second}, recipients, devices); err != errKey {
			t.Errorf("%s: %v", path, err)
		}
	}
	// PKCS #8, as `openssl genpkey` writes it, works the same.
	key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(key)
	pkcs8 := filepath.Join(t.TempDir(), "pkcs8.pem")
	_ = os.WriteFile(pkcs8, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), 0o600)
	s, err := NewService(Config{KeyFile: pkcs8, Subject: "a@b", Timeout: time.Second}, recipients, devices)
	if err != nil {
		t.Fatal(err)
	}
	public, _ := base64.RawURLEncoding.DecodeString(s.PublicKey())
	if len(public) != 65 || public[0] != 4 {
		t.Fatal("public key is not an uncompressed point")
	}
}
