package main

import (
	"bytes"
	"context"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

func pos(term, seq int64) Position { return Position{Term: term, Seq: seq} }

func TestDifferenceBringsTheSameFile(t *testing.T) {
	old := bytes.Repeat([]byte("a"), 3*pageSize)
	for name, data := range map[string][]byte{
		"same":    old,
		"changed": append(append(bytes.Clone(old[:pageSize]), bytes.Repeat([]byte("b"), pageSize)...), old[2*pageSize:]...),
		"longer":  append(bytes.Clone(old), []byte("the end")...),
		"shorter": old[:pageSize+7],
		"empty":   {},
	} {
		got, err := apply(old, len(data), difference(old, data))
		if err != nil || !bytes.Equal(got, data) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if _, err := apply(nil, pageSize, []byte{0, 0, 0, 9, 1}); err == nil {
		t.Error("a page after the end was taken")
	}
}

func TestOnlyAWholeCopyMayStart(t *testing.T) {
	head := &Head{Position: Position{Term: 3, Seq: 7}, Version: "1.38.0"}
	for _, c := range []struct {
		name string
		have Ready
		ok   bool
	}{
		{"whole", Ready{pos(3, 7), "1.38.0"}, true},
		{"more than was told", Ready{pos(3, 8), "1.38.0"}, true},
		{"one change short", Ready{pos(3, 6), "1.38.0"}, false},
		{"another line of states", Ready{pos(4, 1), "1.38.0"}, false},
		{"older server", Ready{pos(3, 7), "1.37.2"}, false},
		{"newer server", Ready{pos(3, 7), "1.40.0"}, true},
	} {
		if able(c.have, head) != c.ok {
			t.Error(c.name)
		}
	}
}

func TestTurn(t *testing.T) {
	head := &Head{Position: pos(1, 5), Version: "1.38.0"}
	whole, behind := Ready{pos(1, 5), "1.38.0"}, Ready{pos(1, 4), "1.38.0"}
	k := &Keeper{config: Config{Host: "yari", Order: []string{"aka", "yari", "fuji"}}}
	for _, c := range []struct {
		name string
		view View
		mine Ready
		yes  bool
	}{
		{"aka is away", View{Head: head}, whole, true},
		{"aka is there", View{Head: head, Ready: map[string]Ready{"aka": whole}}, whole, false},
		{"aka is behind", View{Head: head, Ready: map[string]Ready{"aka": behind}}, whole, true},
		{"asked for", View{Head: head, Want: &Want{To: "yari"}, Ready: map[string]Ready{"aka": whole}}, whole, true},
		{"fuji is asked for", View{Head: head, Want: &Want{To: "fuji"}}, whole, false},
		{"asked for, but behind", View{Head: head, Want: &Want{To: "yari"}}, behind, false},
		{"the voters know nothing", View{}, whole, false},
	} {
		if (k.turn(&c.view, c.mine) == "") != c.yes {
			t.Error(c.name)
		}
	}
}

func put(t *testing.T, s *Store, at, from Position, data string) error {
	t.Helper()
	return s.Put(State{Position: at, Line: []Position{from}, Hash: sum([]byte(data)), Files: map[string]string{}}, []byte(data))
}

func TestAnOldCopyNeverWinsAndLosesNothing(t *testing.T) {
	s := NewStore(t.TempDir())
	if err := put(t, s, pos(2, 9), pos(1, 1), "two"); err != nil {
		t.Fatal(err)
	}
	if put(t, s, pos(2, 8), pos(1, 1), "old") == nil || put(t, s, pos(1, 1), Position{}, "old") == nil {
		t.Error("a state that this copy comes from was taken")
	}
	// The next holder went on from 2.7: 2.8 and 2.9 are only here.
	if err := put(t, s, pos(3, 1), pos(2, 7), "three"); err != nil {
		t.Fatal(err)
	}
	if kept, err := os.ReadFile(filepath.Join(s.dir, "aside/copy-2-9/db.sqlite3")); err != nil || string(kept) != "two" {
		t.Error("the changes that only this machine has are gone")
	}
	again, data := NewStore(s.dir).Get()
	if again.Position != pos(3, 1) || string(data) != "three" {
		t.Error("the copy does not survive a restart")
	}
	if err := os.WriteFile(filepath.Join(s.dir, "copy", again.DB), []byte("damaged"), 0o600); err != nil {
		t.Fatal(err)
	}
	if broken, _ := NewStore(s.dir).Get(); broken.Hash != "" {
		t.Error("a damaged copy counts as a copy")
	}
}

func TestExport(t *testing.T) {
	s, out := NewStore(t.TempDir()), t.TempDir()
	key := []byte("key")
	if err := s.PutFile("rsa_key.pem", sum(key), key); err != nil {
		t.Fatal(err)
	}
	if err := s.Put(State{Position: pos(1, 1), Hash: sum([]byte("db")), Files: map[string]string{"rsa_key.pem": sum(key)}}, []byte("db")); err != nil {
		t.Fatal(err)
	}
	if err := s.Export(out); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(out, "rsa_key.pem")); string(got) != "key" {
		t.Error("a file is missing")
	}
}

func TestNoPathOut(t *testing.T) {
	for name, ok := range map[string]bool{
		"attachments/a/b": true, "sends/x/y": true, "rsa_key.pem": true, "certs/vault.crt": true,
		"../rsa_key": false, "/etc/passwd": false, "attachments/../../x": false, "rsa_key/../db": false,
		"db.sqlite3": false, "icon_cache/x": false,
	} {
		if goodName(name) != ok {
			t.Error(name)
		}
	}
}

func TestAClosedGateLetsNothingOut(t *testing.T) {
	g := NewGate(1, "aka", func(context.Context) error { return nil })
	if g.open() {
		t.Error("a new gate is open")
	}
	g.until.Store(int64(boot()) + 1e9)
	if !g.open() {
		t.Error("the gate stays shut in its time")
	}
	g.closed.Store(true)
	if g.open() {
		t.Error("a closed gate is open")
	}
}

type answers func(*http.Request) int

func (f answers) RoundTrip(r *http.Request) (*http.Response, error) {
	return &http.Response{StatusCode: f(r), Header: http.Header{}, Body: http.NoBody}, nil
}

func TestANewCertificateMayTakeAMoment(t *testing.T) {
	p := &patient{next: answers(func(*http.Request) int { return http.StatusNotFound })}
	ask := func(url string) int {
		r, _ := http.NewRequest(http.MethodPost, url, nil)
		response, _ := p.RoundTrip(r)
		return response.StatusCode
	}
	for range patience {
		if ask("https://acme-v02.api.letsencrypt.org/acme/cert/1") != http.StatusServiceUnavailable {
			t.Error("it gives up early")
		}
	}
	if ask("https://acme-v02.api.letsencrypt.org/acme/cert/1") != http.StatusNotFound {
		t.Error("it never gives up")
	}
	if ask("https://acme-v02.api.letsencrypt.org/directory") != http.StatusNotFound || ask("https://example.com/acme/cert/1") != http.StatusNotFound {
		t.Error("it changes other answers")
	}
}

func TestSettingsAreReadAsSystemdDoes(t *testing.T) {
	got := settings("TOKEN='$argon2id$v=19$a=b'\n\nPLAIN=x\n")
	if len(got) != 2 || got[0] != "TOKEN=$argon2id$v=19$a=b" || got[1] != "PLAIN=x" {
		t.Errorf("%q", got)
	}
}
