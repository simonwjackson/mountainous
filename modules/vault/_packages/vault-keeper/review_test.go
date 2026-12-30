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

func TestReviewConfirmedCopySecondTerm(t *testing.T) {
	for _, c := range []struct {
		name     string
		at, from Position
	}{{"first term after the fork", Position{1005, 1}, Position{5, 7}}, {"second term after the fork", Position{2005, 1}, Position{1005, 3}}} {
		s := NewStore(t.TempDir())
		_ = put(t, s, Position{6, 50}, Position{5, 7}, "fifty confirmed logins")
		err := put(t, s, c.at, c.from, "without them")
		t.Logf("%s: put=%v, set aside=%d", c.name, err, asides(s))
		if asides(s) == 0 {
			t.Errorf("%s: 6.50 was overwritten and nothing is in aside/", c.name)
		}
	}
}

func TestReviewLowerTermAfterAnyway(t *testing.T) {
	aka := NewStore(t.TempDir())
	_ = put(t, aka, Position{1005, 20}, Position{5, 7}, "by hand")
	if err := put(t, aka, Position{7, 1}, Position{6, 50}, "yari's line"); err != nil {
		t.Errorf("aka never takes a copy again: %v", err)
	}
}

func TestReviewVotersForgot(t *testing.T) {
	k := &Keeper{config: Config{Host: "aka", Order: []string{"aka", "yari", "fuji"}, Server: ServerConfig{Version: "1.38.0"}}}
	old, whole := Ready{Position{5, 7}, "1.38.0"}, Ready{Position{6, 50}, "1.38.0"}
	if why := k.turn(&View{Ready: map[string]Ready{"yari": whole}}, old); why == "" {
		t.Error("aka with 5.7 starts by itself although yari has 6.50")
	}
	if able(whole, &Head{Position: Position{6, 1}, Version: "1.38.0"}) {
		t.Error("yari's 6.50 of the other line counts as covering the new 6.1")
	}
	yari := NewStore(t.TempDir())
	_ = put(t, yari, Position{6, 50}, Position{5, 7}, "whole")
	t.Logf("yari takes 6.1 of aka: %v", put(t, yari, Position{6, 1}, Position{5, 7}, "other line"))
	if err := put(t, yari, Position{6, 51}, Position{5, 7}, "other line, later"); err == nil && asides(yari) == 0 {
		t.Error("6.51 of the other line replaced 6.50 and nothing is in aside/")
	}
}

func TestReviewUpgradeHeaderGoesAroundTheGate(t *testing.T) {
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

func TestReviewFilesChangeUnderACompleteCopy(t *testing.T) {
	s := NewStore(t.TempDir())
	old, renewed := []byte("old crt"), []byte("new crt")
	_ = s.PutFile("certs/v.crt", sum(old), old)
	_ = s.Put(State{Position: Position{1, 1}, Hash: sum([]byte("db")), Files: map[string]string{"certs/v.crt": sum(old)}}, []byte("db"))
	_ = s.PutFile("certs/v.crt", sum(renewed), renewed)
	st, _ := s.Get()
	have, _ := os.ReadFile(s.file("certs/v.crt"))
	if sum(have) != st.Files["certs/v.crt"] {
		t.Error("the whole copy now has another file than it says")
	}
	if _, err := s.Open(2, t.TempDir()); err == nil {
		t.Error("and it starts from it without a word")
	}
}
