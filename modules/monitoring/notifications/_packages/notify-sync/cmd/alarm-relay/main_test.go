package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	ns "github.com/simonwjackson/mountainous/notify-sync"
)

type world struct {
	*Relay
	room                         []string
	down, late                   bool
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
		if q.Method == "GET" {
			_, _ = io.WriteString(rw, `{"joined":{"@reader:x":{}}}`)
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
		if w.late {
			// It has the message, and the relay does not hear of it.
			rw.WriteHeader(504)
			return
		}
		_, _ = io.WriteString(rw, `{"event_id":"$1"}`)
	}))
	t.Cleanup(s.Close)
	w.Relay = &Relay{matrix: s.URL, matrixToken: "matrix-token", room: "!r:x", reader: "@reader:x", token: "agent-token", path: filepath.Join(t.TempDir(), "state.json"),
		after: 5 * time.Minute, now: func() time.Time { return w.at }, look: func() (bool, bool, bool) { return w.answers, w.machine, w.connected }}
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
	w.minutes(5)
	if len(w.room) != 1 {
		t.Fatal("back too early", w.room)
	}
	w.minutes(5)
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

// It answers for a moment now and then: one outage, and one end.
func TestComesAndGoesWhileOff(t *testing.T) {
	w := start(t)
	w.answers = false
	w.minutes(10)
	for range 6 {
		w.answers = true
		w.minutes(3)
		w.answers = false
		w.minutes(3)
	}
	w.answers = true
	w.minutes(10)
	if len(w.room) != 2 || !strings.Contains(w.room[1], "from 12:00 PM to 12:46 PM") {
		t.Fatal(w.room)
	}
}

func alarm(name, summary, body string) string {
	data, _ := json.Marshal(ns.Alarm{Name: name, Summary: summary, Body: body})
	return string(data)
}

// says sends an alarm once a minute, as a sender does that has no answer from ntfy.
func (w *world) says(t *testing.T, name, summary string, minutes int) {
	t.Helper()
	for range minutes {
		if code := w.post("agent-token", alarm(name, summary, w.at.Format(clock))); code != 200 {
			t.Fatal("refused", code)
		}
		w.at = w.at.Add(time.Minute)
	}
}
func (w *world) heard() string {
	said := []string{}
	for _, m := range w.room {
		said = append(said, strings.SplitN(m, "\n", 2)[0])
	}
	return strings.Join(said, ", ")
}

// Down, back, down again: the last word in the room is the truth.
func TestAnOutageThatComesBack(t *testing.T) {
	w := start(t)
	w.says(t, "f", "off", 30)
	w.says(t, "f", "back", 3)
	w.says(t, "f", "off", 30)
	if w.heard() != "off, back, off" {
		t.Fatal(w.heard())
	}
}

// The same with a single "back" that ntfy took at once after it.
func TestOneShortBack(t *testing.T) {
	w := start(t)
	w.says(t, "f", "off", 10)
	w.says(t, "f", "back", 1)
	w.says(t, "f", "off", 10)
	if w.heard() != "off, back, off" {
		t.Fatal(w.heard())
	}
}

// As the bridge watch does: two alarms, tried in turn. Real news still comes.
func TestTwoAlarmsInTurn(t *testing.T) {
	w := start(t)
	for range 60 {
		w.says(t, "bridge", "one", 1)
		w.says(t, "bridge", "two", 1)
	}
	if w.heard() != "one, two" {
		t.Fatal(w.heard())
	}
	w.says(t, "bridge", "three", 3)
	if w.heard() != "one, two, three" {
		t.Fatal(w.heard())
	}
}

// The word that it is back went through ntfy, so nobody here heard it.
func TestTheSameWordsAfterSilence(t *testing.T) {
	w := start(t)
	w.says(t, "f", "off", 3)
	w.at = w.at.Add(10 * time.Minute)
	w.says(t, "f", "off", 1)
	if w.heard() != "off" {
		t.Fatal("a pause of its tries is no new outage", w.heard())
	}
	w.at = w.at.Add(20 * time.Minute)
	w.says(t, "f", "off", 1)
	if w.heard() != "off, off" {
		t.Fatal(w.heard())
	}
}
func TestOneThatNeverStops(t *testing.T) {
	w := start(t)
	w.says(t, "f", "off", 13*60)
	if w.heard() != "off, off, off" {
		t.Fatal(w.heard())
	}
}
func TestTwoSendersDoNotEndEachOther(t *testing.T) {
	w := start(t)
	for range 10 {
		w.says(t, "a", "off", 1)
		w.says(t, "b", "off", 1)
	}
	if w.heard() != "off, off" {
		t.Fatal(w.heard())
	}
}

// Matrix takes the message and answers too late, for ten minutes.
func TestASlowMatrixHasItOnce(t *testing.T) {
	w := start(t)
	w.late = true
	for range 10 {
		if w.post("agent-token", alarm("f", "off", w.at.Format(clock))) != 502 {
			t.Fatal("says it has what it does not know")
		}
		w.at = w.at.Add(time.Minute)
	}
	w.late = false
	w.says(t, "f", "off", 5)
	if w.heard() != "off" || w.state.All.Count != 1 || w.state.Senders["f"].Count != 1 {
		t.Fatal(w.heard(), w.state.All, w.state.Senders)
	}
}

// What a slow Matrix may have counts too.
func TestTheLimitCountsWhatMayHaveArrived(t *testing.T) {
	w := start(t)
	w.late = true
	for i := range 40 {
		w.post("agent-token", alarm(strings.Repeat("n", 1+i/4), strings.Repeat("x", i+1), ""))
	}
	if len(w.room) != mostPerHour {
		t.Fatal(len(w.room))
	}
}
func TestANoisySenderLeavesRoom(t *testing.T) {
	w := start(t)
	for i := range 60 {
		w.post("agent-token", alarm("noisy", strings.Repeat("x", i+1), ""))
	}
	if len(w.room) != mostOfOne || !strings.Contains(w.room[mostOfOne-1], "More alarms may come") {
		t.Fatal(len(w.room))
	}
	w.says(t, "quiet", "off", 3)
	if len(w.room) != mostOfOne+1 {
		t.Fatal("the other sender was not heard")
	}
	w.at = w.at.Add(time.Hour)
	w.says(t, "noisy", "again", 1)
	if len(w.room) != mostOfOne+2 {
		t.Fatal("the hour did not end")
	}
}
func TestARestartKeepsWhatWasSaid(t *testing.T) {
	w := start(t)
	w.says(t, "f", "off", 5)
	data, err := os.ReadFile(w.path)
	next := start(t)
	if err != nil || json.Unmarshal(data, &next.state) != nil {
		t.Fatal(err)
	}
	next.at = w.at
	next.says(t, "f", "off", 5)
	if next.heard() != "" {
		t.Fatal(next.heard())
	}
}
func TestHealth(t *testing.T) {
	w := start(t)
	look := func(token string) int {
		q := httptest.NewRequest("GET", "/health", nil)
		q.Header.Set("Authorization", "Bearer "+token)
		a := httptest.NewRecorder()
		w.ServeHTTP(a, q)
		return a.Code
	}
	if look("agent-token") != 200 || look("other") != 401 || len(w.room) != 0 {
		t.Fatal("a good relay does not say so, or it wrote")
	}
	w.reader = "@somebody:x"
	if look("agent-token") != 502 {
		t.Fatal("nobody reads, and it does not say so")
	}
	w.reader, w.down = "@reader:x", true
	if look("agent-token") != 502 {
		t.Fatal("Matrix is away, and it does not say so")
	}
}
func TestWhatItTakes(t *testing.T) {
	w := start(t)
	if w.post("other", alarm("a", "s", "b")) != 401 || w.post("", alarm("a", "s", "b")) != 401 || w.post("agent-token", "{}") != 400 {
		t.Fatal("took what it must refuse")
	}
	w.down = true
	if w.post("agent-token", alarm("a", "s", "b")) != 502 {
		t.Fatal("says it has what it has not")
	}
	w.down = false
	if w.post("agent-token", alarm("a", "s", "b")) != 200 || w.post("agent-token", alarm("pi", "Finished", "")) != 200 || len(w.room) != 1 || w.room[0] != "s\nb" {
		t.Fatal(w.room)
	}
}
