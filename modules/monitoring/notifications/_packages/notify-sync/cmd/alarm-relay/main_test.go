package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	ns "github.com/simonwjackson/mountainous/notify-sync"
)

type world struct {
	*Relay
	room                         []string
	down                         bool
	answers, machine, connected  bool
	at                           time.Time
}

func start(t *testing.T) *world {
	t.Helper()
	w := &world{answers: true, machine: true, connected: true, at: time.Date(2026, 12, 29, 12, 0, 0, 0, time.UTC)}
	seen := map[string]bool{}
	s := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, q *http.Request) {
		if w.down || q.Header.Get("Authorization") != "Bearer matrix-token" {
			rw.WriteHeader(500)
			return
		}
		var m struct{ Msgtype, Body string }
		_ = json.NewDecoder(q.Body).Decode(&m)
		if m.Msgtype != "m.text" {
			t.Error("a message that does not ring")
		}
		if !seen[q.URL.Path] {
			seen[q.URL.Path] = true
			w.room = append(w.room, m.Body)
		}
		_, _ = io.WriteString(rw, `{"event_id":"$1"}`)
	}))
	t.Cleanup(s.Close)
	w.Relay = &Relay{matrix: s.URL, matrixToken: "matrix-token", room: "!r:x", token: "agent-token", path: filepath.Join(t.TempDir(), "state.json"),
		after: 5 * time.Minute, now: func() time.Time { return w.at }, look: func() (bool, bool, bool) { return w.answers, w.machine, w.connected },
		state: State{Given: map[string]time.Time{}}}
	return w
}
func (w *world) minutes(n int) {
	for range n {
		w.watch()
		w.at = w.at.Add(time.Minute)
	}
}
func (w *world) post(token, body string) int {
	q := httptest.NewRequest("POST", "/alarm", strings.NewReader(body))
	q.Header.Set("Authorization", "Bearer "+token)
	a := httptest.NewRecorder()
	w.ServeHTTP(a, q)
	return a.Code
}

func TestDeadAndBack(t *testing.T) {
	w := start(t)
	w.minutes(3)
	w.answers, w.machine = false, false
	w.minutes(5)
	if len(w.room) != 0 {
		t.Fatal("told too early", w.room)
	}
	w.minutes(30)
	if len(w.room) != 1 || !strings.HasPrefix(w.room[0], "Rakku does not answer since 12:03 PM.") {
		t.Fatal(w.room)
	}
	w.answers = true
	w.minutes(10)
	if len(w.room) != 2 || !strings.HasPrefix(w.room[1], "Rakku takes alarms again. It did not from 12:03 PM to 12:38 PM.") {
		t.Fatal(w.room)
	}
}
func TestAShortGapSaysNothing(t *testing.T) {
	w := start(t)
	for range 5 {
		w.answers = false
		w.minutes(4)
		w.answers = true
		w.minutes(1)
	}
	if len(w.room) != 0 {
		t.Fatal(w.room)
	}
}
func TestOnlyNtfyIsOff(t *testing.T) {
	w := start(t)
	w.answers = false
	w.minutes(8)
	if len(w.room) != 1 || !strings.HasPrefix(w.room[0], "Rakku is on, but it takes no alarms") {
		t.Fatal(w.room)
	}
}
func TestCutOffItselfSaysNothing(t *testing.T) {
	w := start(t)
	w.answers, w.machine, w.connected = false, false, false
	w.minutes(60)
	if len(w.room) != 0 {
		t.Fatal(w.room)
	}
}

// The room was away when it should have been told: it is told later, once.
func TestMatrixComesBack(t *testing.T) {
	w := start(t)
	w.answers, w.down = false, true
	w.minutes(10)
	w.down = false
	w.minutes(10)
	if len(w.room) != 1 {
		t.Fatal(w.room)
	}
}
func TestARestartRemembers(t *testing.T) {
	w := start(t)
	w.answers = false
	w.minutes(10)
	next := start(t)
	next.answers, next.at, next.state = false, w.at, w.state
	next.minutes(10)
	if len(next.room) != 0 {
		t.Fatal("told again", next.room)
	}
}
func TestAlarms(t *testing.T) {
	w := start(t)
	alarm := func(name, summary, body string) string {
		data, _ := json.Marshal(ns.Alarm{Name: name, Summary: summary, Body: body})
		return string(data)
	}
	if w.post("other", alarm("a", "s", "b")) != 401 || w.post("", alarm("a", "s", "b")) != 401 || w.post("agent-token", "{}") != 400 {
		t.Fatal("took what it must refuse")
	}
	w.down = true
	if w.post("agent-token", alarm("a", "Forgerie does not answer", "5 minutes")) != 502 {
		t.Fatal("says it has what it has not")
	}
	w.down = false
	for _, body := range []string{"6 minutes", "7 minutes"} {
		if w.post("agent-token", alarm("a", "Forgerie does not answer", body)) != 200 {
			t.Fatal("refused")
		}
		w.at = w.at.Add(time.Minute)
	}
	if w.post("agent-token", alarm("pi", "Finished", "")) != 200 || len(w.room) != 1 || w.room[0] != "Forgerie does not answer\n6 minutes" {
		t.Fatal(w.room)
	}
	w.at = w.at.Add(repeatAfter)
	w.post("agent-token", alarm("a", "Forgerie does not answer", "still"))
	for i := range 40 {
		w.post("agent-token", alarm("b", strings.Repeat("x", i+1), ""))
	}
	if len(w.room) != 1+mostPerHour || !strings.Contains(w.room[mostPerHour], "More alarms may come") {
		t.Fatal(len(w.room))
	}
}
