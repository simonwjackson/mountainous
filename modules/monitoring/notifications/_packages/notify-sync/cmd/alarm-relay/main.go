// The second way for alarms. ntfy runs on one machine; when that is dead, this
// writes the alarms into a Matrix room instead, on another machine.
//
//   - POST /alarm: a copy from `notify`, which ntfy did not take
//   - every minute it asks ntfy itself, and says when it does not answer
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
	repeatAfter = 6 * time.Hour
	mostPerHour = 20
	clock       = "3:04 PM"
)

// State is on the disk, so that a restart neither forgets nor repeats.
type State struct {
	Bad   time.Time            `json:"bad"`   // the first look without an answer, or zero
	Told  bool                 `json:"told"`  // the room knows of it
	Given map[string]time.Time `json:"given"` // what the room has, and since when
	Hour  time.Time            `json:"hour"`
	Count int                  `json:"count"`
}

type Relay struct {
	matrix, matrixToken, room, token string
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
	if q.Method != "POST" || q.URL.Path != "/alarm" {
		http.NotFound(w, q)
		return
	}
	given := strings.TrimPrefix(q.Header.Get("Authorization"), "Bearer ")
	if r.token == "" || subtle.ConstantTimeCompare([]byte(given), []byte(r.token)) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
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
	now := r.now()
	for key, at := range r.state.Given {
		if now.Sub(at) >= repeatAfter {
			delete(r.state.Given, key)
		}
	}
	// Without the body: senders try again and count the minutes in it.
	key := a.Name + "\x00" + a.Summary
	if _, known := r.state.Given[key]; known {
		return nil
	}
	if now.Sub(r.state.Hour) >= time.Hour {
		r.state.Hour, r.state.Count = now, 0
	}
	if r.state.Count >= mostPerHour {
		return errors.New("more than an hour takes")
	}
	text := a.Summary
	if a.Body != "" {
		text += "\n" + a.Body
	}
	if r.state.Count == mostPerHour-1 {
		text += "\n\nMore alarms may come. The next ones are only in the logs, for an hour."
	}
	if err := r.write(fmt.Sprint(key, now.Unix()/60), text); err != nil {
		return err
	}
	r.state.Given[key] = now
	r.state.Count++
	r.save()
	return nil
}

// watch is one look at ntfy.
func (r *Relay) watch() {
	answers, machine, connected := r.look()
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	switch {
	case answers && r.state.Told:
		text := fmt.Sprintf("Rakku takes alarms again. It did not from %s to %s. Alarms come the usual way now.", r.state.Bad.Format(clock), now.Format(clock))
		if err := r.write("back "+r.state.Bad.String(), text); err != nil {
			log.Print("not told that it is back: ", err)
			return
		}
		r.state = State{Given: map[string]time.Time{}}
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
		if err := r.write("gone "+r.state.Bad.String(), text+" Until it is back, alarms of the other machines come here."); err != nil {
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
		matrix: strings.TrimRight(*matrix, "/"), matrixToken: read(filepath.Join(*folder, "token")), room: read(filepath.Join(*folder, "room")),
		token: read(*tokenFile), path: filepath.Join(*folder, "state.json"), after: *after, now: time.Now,
		look: looker(strings.TrimRight(*ntfy, "/"), *machine, strings.Split(*witness, ",")),
	}
	if data, err := os.ReadFile(r.path); err == nil && json.Unmarshal(data, &r.state) != nil {
		log.Print("state unreadable, starting anew")
		r.state = State{}
	}
	if r.state.Given == nil {
		r.state.Given = map[string]time.Time{}
	}
	go func() {
		for {
			r.watch()
			time.Sleep(*every)
		}
	}()
	server := &http.Server{Addr: *listen, Handler: r, ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second}
	log.Fatal(server.ListenAndServe())
}
