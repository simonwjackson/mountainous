// The second way for alarms. ntfy runs on one machine; when that is dead, this
// writes the alarms into a Matrix room instead, on another machine.
//
//   - POST /alarm: a copy from `notify`, which ntfy did not take
//   - every minute it asks ntfy itself, and says when it does not answer
//   - GET /health: whether an alarm would arrive, for a look from elsewhere
package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	ns "github.com/simonwjackson/mountainous/notify-sync"
)

const (
	// A sender tries again about once a minute until ntfy has its message. One that
	// was silent for longer means something new, also with the same words.
	tryAgain    = 15 * time.Minute
	repeatAfter = 6 * time.Hour // for one that never stops
	goodFor     = 5 * time.Minute
	mostPerHour = 20
	mostOfOne   = 8 // so that a noisy sender leaves room for the others
	clock       = "3:04 PM"
)

// Said is one message of a sender, with the same summary.
type Said struct {
	First time.Time `json:"first"` // its first try: part of the key at the Matrix server
	Last  time.Time `json:"last"`  // its newest try
	Given bool      `json:"given"` // the room has it
}

// Hour counts the messages of the last hour.
type Hour struct {
	Start time.Time `json:"start"`
	Count int       `json:"count"`
}

func (h Hour) at(now time.Time) Hour {
	if now.Sub(h.Start) >= time.Hour {
		return Hour{Start: now}
	}
	return h
}

// State is on the disk, so that a restart neither forgets nor repeats.
type State struct {
	Bad     time.Time                  `json:"bad"`  // the first look without an answer, or zero
	Good    time.Time                  `json:"good"` // after Told: the first look with one again, or zero
	Told    bool                       `json:"told"` // the room knows of it
	Said    map[string]map[string]Said `json:"said"` // by sender and summary
	All     Hour                       `json:"all"`
	Senders map[string]Hour            `json:"senders"`
}

func (s *State) ready() {
	if s.Said == nil {
		s.Said = map[string]map[string]Said{}
	}
	if s.Senders == nil {
		s.Senders = map[string]Hour{}
	}
}

type Relay struct {
	matrix, matrixToken, room, reader, token string
	path                             string
	after                            time.Duration
	look                             func() (answers, machine, connected bool)
	now                              func() time.Time
	mu                               sync.Mutex
	state                            State
}

func (r *Relay) save() {
	data, err := json.Marshal(r.state)
	if err == nil {
		err = os.WriteFile(r.path+".new", data, 0o600)
	}
	if err == nil {
		err = os.Rename(r.path+".new", r.path)
	}
	if err != nil {
		log.Print("state not kept: ", err)
	}
}

// write puts plain text into the room. Not a notice: those do not ring.
func (r *Relay) write(key, text string) error {
	data, _ := json.Marshal(map[string]string{"msgtype": "m.text", "body": text})
	sum := sha256.Sum256([]byte(key))
	// The same key is the same message for the server, so a retry does not double it.
	target := r.matrix + "/_matrix/client/v3/rooms/" + url.PathEscape(r.room) + "/send/m.room.message/" + hex.EncodeToString(sum[:12])
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "PUT", target, bytes.NewReader(data))
	if err != nil {
		return errors.New("invalid Matrix address")
	}
	req.Header.Set("Authorization", "Bearer "+r.matrixToken)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return errors.New("Matrix does not answer")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("Matrix HTTP %d", res.StatusCode)
	}
	return nil
}

func (r *Relay) ServeHTTP(w http.ResponseWriter, q *http.Request) {
	given := strings.TrimPrefix(q.Header.Get("Authorization"), "Bearer ")
	if r.token == "" || subtle.ConstantTimeCompare([]byte(given), []byte(r.token)) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	switch q.Method + " " + q.URL.Path {
	case "GET /health":
		if err := r.health(); err != nil {
			log.Print("an alarm would not arrive: ", err)
			w.WriteHeader(http.StatusBadGateway)
		}
		return
	case "POST /alarm":
	default:
		http.NotFound(w, q)
		return
	}
	var a ns.Alarm
	if json.NewDecoder(io.LimitReader(q.Body, 16<<10)).Decode(&a) != nil || a.Name == "" || a.Summary == "" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	if err := r.take(a); err != nil {
		log.Print("not in the room: ", err)
		w.WriteHeader(http.StatusBadGateway)
	}
}

func (r *Relay) take(a ns.Alarm) error {
	// An agent that says it has finished is no alarm.
	if a.Name == "pi" {
		return nil
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.state.ready()
	now := r.now()
	r.tidy(now)
	// Without the body: senders count the minutes in it while they try again.
	said, known := r.state.Said[a.Name][a.Summary]
	if known && r.endOthers(a.Name, a.Summary, said) {
		known = false
	}
	said.Last = now
	if known && said.Given && now.Sub(said.First) < repeatAfter {
		r.state.Said[a.Name][a.Summary] = said
		r.save()
		return nil
	}
	if !known || said.Given {
		all, one := r.state.All.at(now), r.state.Senders[a.Name].at(now)
		if all.Count >= mostPerHour || one.Count >= mostOfOne {
			return errors.New("more than an hour takes")
		}
		// Counted now, given or not: a slow server can still take it.
		all.Count++
		one.Count++
		r.state.All, r.state.Senders[a.Name] = all, one
		said.First, said.Given = now, false
	}
	if r.state.Said[a.Name] == nil {
		r.state.Said[a.Name] = map[string]Said{}
	}
	r.state.Said[a.Name][a.Summary] = said
	r.save()
	text := a.Summary
	if a.Body != "" {
		text += "\n" + a.Body
	}
	if r.state.All.Count == mostPerHour || r.state.Senders[a.Name].Count == mostOfOne {
		text += "\n\nMore alarms may come. The next ones are only in the logs, for an hour."
	}
	// The first try's time stays in the key until the room has it, so that a server
	// that takes a message and answers too late does not get it twice.
	if err := r.write(a.Name+"\x00"+a.Summary+"\x00"+said.First.UTC().Format(time.RFC3339Nano), text); err != nil {
		return err
	}
	said.Given = true
	r.state.Said[a.Name][a.Summary] = said
	r.save()
	return nil
}

// endOthers forgets what a sender said before, once it repeats this message and did
// not try the other in between: when it says the other again, that is news. Two that
// it tries in turn both stay. It returns true when one that ended began after this
// message: down, back, down. Then this one is news too, or "back" would be the last word.
func (r *Relay) endOthers(name, summary string, said Said) bool {
	news := false
	for other, old := range r.state.Said[name] {
		if other != summary && old.Last.Before(said.Last) {
			delete(r.state.Said[name], other)
			news = news || old.First.After(said.First)
		}
	}
	return news
}

// tidy forgets what no sender repeats any more, and full hours.
func (r *Relay) tidy(now time.Time) {
	for name, of := range r.state.Said {
		for summary, said := range of {
			if now.Sub(said.Last) >= tryAgain {
				delete(of, summary)
			}
		}
		if len(of) == 0 {
			delete(r.state.Said, name)
		}
	}
	for name, hour := range r.state.Senders {
		if now.Sub(hour.Start) >= time.Hour {
			delete(r.state.Senders, name)
		}
	}
}

// health looks whether an alarm would arrive, without writing one: the room is
// there for this account, and its reader is in it.
func (r *Relay) health() error {
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", r.matrix+"/_matrix/client/v3/rooms/"+url.PathEscape(r.room)+"/joined_members", nil)
	if err != nil {
		return errors.New("invalid Matrix address")
	}
	req.Header.Set("Authorization", "Bearer "+r.matrixToken)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return errors.New("Matrix does not answer")
	}
	defer res.Body.Close()
	var members struct{ Joined map[string]any }
	if res.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&members) != nil {
		return fmt.Errorf("Matrix HTTP %d", res.StatusCode)
	}
	if _, in := members.Joined[r.reader]; !in {
		return errors.New("nobody reads the room")
	}
	return nil
}

// watch is one look at ntfy.
func (r *Relay) watch() {
	answers, machine, connected := r.look()
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	switch {
	case answers && r.state.Told && r.state.Good.IsZero():
		r.state.Good = now
	case answers && r.state.Told && now.Sub(r.state.Good) < goodFor:
		return
	case answers && r.state.Told:
		text := fmt.Sprintf("Rakku takes alarms again. It did not from %s to %s. Alarms come the usual way now.", r.state.Bad.Format(clock), r.state.Good.Format(clock))
		if err := r.write("back "+r.state.Bad.UTC().String(), text); err != nil {
			log.Print("not told that it is back: ", err)
			return
		}
		r.state.Bad, r.state.Good, r.state.Told = time.Time{}, time.Time{}, false
	case !answers && !r.state.Good.IsZero():
		// It came and went: still the same outage.
		r.state.Good = time.Time{}
	case answers && !r.state.Bad.IsZero():
		r.state.Bad = time.Time{}
	case answers:
		return
	case !connected && r.state.Bad.IsZero():
		// No other machine answers either: this one is cut off, not Rakku.
		return
	case r.state.Bad.IsZero():
		r.state.Bad = now
	case connected && !r.state.Told && now.Sub(r.state.Bad) >= r.after:
		text := "Rakku does not answer since " + r.state.Bad.Format(clock) + ". Home Assistant and the AI gateway are on it."
		if machine {
			text = "Rakku is on, but it takes no alarms since " + r.state.Bad.Format(clock) + "."
		}
		if err := r.write("gone "+r.state.Bad.UTC().String(), text+" Until it is back, alarms of the other machines come here."); err != nil {
			log.Print("not told that it is gone: ", err)
			return
		}
		r.state.Told = true
	default:
		return
	}
	r.save()
}

func reach(address string) bool {
	c, err := net.DialTimeout("tcp", address, 5*time.Second)
	if err != nil {
		return false
	}
	c.Close()
	return true
}

func looker(ntfy, machine string, witnesses []string) func() (bool, bool, bool) {
	client := &http.Client{Timeout: 15 * time.Second}
	return func() (bool, bool, bool) {
		if res, err := client.Get(ntfy + "/v1/health"); err == nil {
			var health struct{ Healthy bool }
			err = json.NewDecoder(io.LimitReader(res.Body, 4096)).Decode(&health)
			res.Body.Close()
			if err == nil && res.StatusCode == http.StatusOK && health.Healthy {
				return true, true, true
			}
		}
		if reach(machine) {
			return false, true, true
		}
		for _, w := range witnesses {
			if reach(w) {
				return false, false, true
			}
		}
		return false, false, false
	}
}

func main() {
	listen := flag.String("listen", "127.0.0.1:2587", "address")
	ntfy := flag.String("ntfy", "", "ntfy base URL")
	machine := flag.String("machine", "", "HOST:PORT of the machine that ntfy is on")
	witness := flag.String("witness", "", "HOST:PORT of other machines, with commas")
	matrix := flag.String("matrix", "http://127.0.0.1:8008", "Matrix client API")
	reader := flag.String("reader", "", "Matrix user who reads the room")
	folder := flag.String("state", "", "folder with the files token and room")
	tokenFile := flag.String("token-file", "", "the agents' ntfy token")
	after := flag.Duration("after", 5*time.Minute, "without an answer until it is told")
	every := flag.Duration("every", time.Minute, "between two looks")
	flag.Parse()
	read := func(path string) string {
		text, err := ns.ReadToken(path)
		if err != nil || text == "" {
			log.Fatal(filepath.Base(path), ": not there")
		}
		return text
	}
	r := &Relay{
		matrix: strings.TrimRight(*matrix, "/"), matrixToken: read(filepath.Join(*folder, "token")), room: read(filepath.Join(*folder, "room")), reader: *reader,
		token: read(*tokenFile), path: filepath.Join(*folder, "state.json"), after: *after, now: time.Now,
		look: looker(strings.TrimRight(*ntfy, "/"), *machine, strings.Split(*witness, ",")),
	}
	if data, err := os.ReadFile(r.path); err == nil && json.Unmarshal(data, &r.state) != nil {
		log.Print("state unreadable, starting anew")
		r.state = State{}
	}
	r.state.ready()
	go func() {
		for {
			r.watch()
			time.Sleep(*every)
		}
	}()
	server := &http.Server{Addr: *listen, Handler: r, ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second}
	log.Fatal(server.ListenAndServe())
}
