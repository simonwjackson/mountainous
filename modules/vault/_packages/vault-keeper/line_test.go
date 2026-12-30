package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"testing"
)

func asides(s *Store) int { f, _ := filepath.Glob(filepath.Join(s.dir, "aside", "*")); return len(f) }

func TestConfirmedCopySecondTerm(t *testing.T) {
	for _, c := range []struct {
		name     string
		at, from Position
	}{{"first term after the fork", pos(1005, 1), pos(5, 7)}, {"second term after the fork", pos(2005, 1), pos(1005, 3)}} {
		s := NewStore(t.TempDir())
		_ = put(t, s, pos(6, 50), pos(5, 7), "fifty confirmed logins")
		err := put(t, s, c.at, c.from, "without them")
		t.Logf("%s: put=%v, set aside=%d", c.name, err, asides(s))
		if asides(s) == 0 {
			t.Errorf("%s: 6.50 was overwritten and nothing is in aside/", c.name)
		}
	}
}

func TestLowerTermAfterAnyway(t *testing.T) {
	aka := NewStore(t.TempDir())
	_ = put(t, aka, pos(1005, 20), pos(5, 7), "by hand")
	if err := put(t, aka, pos(7, 1), pos(6, 50), "yari's line"); err != nil {
		t.Errorf("aka never takes a copy again: %v", err)
	}
}

// Voters that lost their memory can give a number twice: here 6 for yari's term
// and again for aka's.
func TestVotersForgot(t *testing.T) {
	k := &Keeper{config: Config{Host: "aka", Order: []string{"aka", "yari", "fuji"}, Server: ServerConfig{Version: "1.38.0"}}}
	yaris, akas := Position{6, 50, "yari's"}, Position{6, 1, "aka's"}
	old, whole := Ready{pos(5, 7), "1.38.0"}, Ready{yaris, "1.38.0"}
	view := &View{Ready: map[string]Ready{"yari": whole}}
	if k.turn(view, old) == "" {
		t.Error("aka with 5.7 starts by itself although yari has 6.50")
	}
	if view.top() != 6 {
		t.Error("the next term can have a number that yari has already")
	}
	if able(whole, &Head{Position: akas, Version: "1.38.0"}) {
		t.Error("yari's 6.50 counts as covering aka's 6.1")
	}
	for _, next := range []Position{akas, {6, 51, "aka's"}} {
		yari := NewStore(t.TempDir())
		_ = put(t, yari, yaris, pos(5, 7), "whole")
		if err := put(t, yari, next, pos(5, 7), "other line"); err != nil || asides(yari) != 1 {
			t.Errorf("%v replaced 6.50: %v, set aside: %d", next, err, asides(yari))
		}
	}
}

func TestNothingAsideIsOverwritten(t *testing.T) {
	s := NewStore(t.TempDir())
	for i, id := range []string{"a", "b", "c"} {
		_ = put(t, s, Position{6, 50, id}, pos(5, 7), "changes of "+id)
		_ = put(t, s, pos(int64(7+i), 1), pos(5, 7), "without them")
	}
	for name, want := range map[string]string{"copy-6-50": "a", "copy-6-50-2": "b", "copy-6-50-3": "c"} {
		if kept, _ := os.ReadFile(filepath.Join(s.dir, "aside", name, "db.sqlite3")); string(kept) != "changes of "+want {
			t.Errorf("%s has %q", name, kept)
		}
	}
}

func TestNoCommandGoesPastAnOlderServer(t *testing.T) {
	k := &Keeper{config: Config{Host: "aka", Server: ServerConfig{Version: "1.38.0"}}}
	for _, c := range []struct {
		state string
		head  *Head
		fits  bool
	}{{"1.38.0", nil, true}, {"1.37.0", &Head{Version: "1.38.0"}, true}, {"1.39.0", nil, false}, {"1.38.0", &Head{Version: "1.39.0"}, false}} {
		if (k.outdated(State{Version: c.state}, c.head) == "") != c.fits {
			t.Errorf("%+v", c)
		}
	}
}

func TestUpgradeHeaderGoesAroundTheGate(t *testing.T) {
	back := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200); _, _ = w.Write([]byte("saved")) }))
	defer back.Close()
	u, _ := url.Parse(back.URL)
	port, _ := strconv.Atoi(u.Port())
	g := NewGate(port, "aka", func(context.Context) error { return errors.New("not the holder") })
	g.until.Store(int64(boot()) + 1e10)
	front := httptest.NewServer(g)
	defer front.Close()
	for _, up := range []string{"", "h2c"} {
		r, _ := http.NewRequest("POST", front.URL+"/api/ciphers", nil)
		if up != "" {
			r.Header.Set("Upgrade", up)
			r.Header.Set("Connection", "Upgrade")
		}
		a, err := http.DefaultClient.Do(r)
		if err == nil && a.StatusCode == 200 {
			t.Errorf("Upgrade=%q: a POST was answered 200 though it is not safe", up)
		} else {
			t.Logf("Upgrade=%q: held back (%v)", up, err)
		}
	}
}

func TestFilesChangeUnderACompleteCopy(t *testing.T) {
	s, certs := NewStore(t.TempDir()), t.TempDir()
	old, renewed := []byte("old crt"), []byte("new crt")
	_ = s.PutFile("certs/v.crt", sum(old), old)
	_ = s.Put(State{Position: pos(1, 1), Hash: sum([]byte("db")), Files: map[string]string{"certs/v.crt": sum(old)}}, []byte("db"))
	_ = s.PutFile("certs/v.crt", sum(renewed), renewed)
	if _, err := s.Open(2, certs); err != nil {
		t.Fatal(err)
	}
	if have, _ := os.ReadFile(filepath.Join(certs, "v.crt")); string(have) != "old crt" {
		t.Errorf("it starts with a file that is not of its copy: %q", have)
	}
}
