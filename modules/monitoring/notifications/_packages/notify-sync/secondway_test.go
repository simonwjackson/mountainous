package notifysync

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

func ntfyThat(t *testing.T, answer http.HandlerFunc) *Client {
	t.Helper()
	s := httptest.NewServer(answer)
	t.Cleanup(s.Close)
	c, err := NewClient(s.URL, s.URL, "agent-token", "")
	if err != nil {
		t.Fatal(err)
	}
	return c
}
func relayThat(t *testing.T, got *atomic.Int32, answer http.HandlerFunc) string {
	t.Helper()
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var a Alarm
		if r.Header.Get("Authorization") != "Bearer agent-token" || json.NewDecoder(r.Body).Decode(&a) != nil || a != (Alarm{"n", "s", "b"}) {
			t.Error("the relay got something else")
		}
		got.Add(1)
		answer(w, r)
	}))
	t.Cleanup(s.Close)
	return s.URL
}

var (
	input = SendInput{Name: "n", Summary: "s", Body: "b"}
	takes = func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(`{"id":"1"}`)) }
	busy  = func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(503) }
	quiet = func(string) {}
)

func TestNtfyAloneWhenItTakesTheMessage(t *testing.T) {
	var got atomic.Int32
	seq, err := SendWithSecondWay(context.Background(), ntfyThat(t, takes), input, relayThat(t, &got, takes), time.Second, quiet)
	if err != nil || seq == "" || got.Load() != 0 {
		t.Fatal("the second way was used, or the first one failed", err)
	}
}

// The caller must hear of the failure, whatever the relay says: it tries again.
func TestARefusalStaysARefusal(t *testing.T) {
	for _, relay := range []http.HandlerFunc{takes, busy} {
		var got atomic.Int32
		if _, err := SendWithSecondWay(context.Background(), ntfyThat(t, busy), input, relayThat(t, &got, relay), time.Second, quiet); err == nil || got.Load() != 1 {
			t.Fatal("err", err, "copies", got.Load())
		}
	}
	if _, err := SendWithSecondWay(context.Background(), ntfyThat(t, busy), input, "http://127.0.0.1:1", time.Second, quiet); err == nil {
		t.Fatal("a dead relay hid the failure")
	}
	if _, err := SendWithSecondWay(context.Background(), ntfyThat(t, busy), input, "://", time.Second, func(string) { panic("fault") }); err == nil {
		t.Fatal("a fault of the second way hid the failure")
	}
}

// Slow is not lost: the attempt goes on, and its success counts, also with a
// relay that hangs.
func TestASlowNtfyStillGetsIt(t *testing.T) {
	var got atomic.Int32
	slow := func(w http.ResponseWriter, r *http.Request) { time.Sleep(300 * time.Millisecond); takes(w, r) }
	hangs := func(http.ResponseWriter, *http.Request) { time.Sleep(2 * time.Second) }
	began := time.Now()
	seq, err := SendWithSecondWay(context.Background(), ntfyThat(t, slow), input, relayThat(t, &got, hangs), 50*time.Millisecond, quiet)
	if err != nil || seq == "" || got.Load() != 1 || time.Since(began) > time.Second {
		t.Fatal(err, got.Load(), time.Since(began))
	}
}
func TestTheRelayGetsItBeforeTheCallerGivesUp(t *testing.T) {
	var got atomic.Int32
	dead := func(http.ResponseWriter, *http.Request) { time.Sleep(700 * time.Millisecond) }
	c := ntfyThat(t, dead)
	c.HTTP.Timeout = 600 * time.Millisecond
	relay := relayThat(t, &got, takes)
	go func() { _, _ = SendWithSecondWay(context.Background(), c, input, relay, 50*time.Millisecond, quiet) }()
	time.Sleep(300 * time.Millisecond)
	if got.Load() != 1 {
		t.Fatal("no copy while ntfy still hangs")
	}
	time.Sleep(500 * time.Millisecond)
}
