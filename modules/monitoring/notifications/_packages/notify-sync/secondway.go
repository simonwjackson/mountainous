package notifysync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"time"
)

// Alarm is what the relay on another machine takes when ntfy does not.
type Alarm struct {
	Name    string `json:"name"`
	Summary string `json:"summary"`
	Body    string `json:"body"`
}

const secondWayTimeout = 8 * time.Second

// HandOver gives a copy of an alarm to the relay (cmd/alarm-relay).
func HandOver(ctx context.Context, relay, token string, a Alarm) error {
	ctx, cancel := context.WithTimeout(ctx, secondWayTimeout)
	defer cancel()
	data, err := json.Marshal(a)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, "POST", relay+"/alarm", bytes.NewReader(data))
	if err != nil {
		return errors.New("invalid relay URL")
	}
	req.Header.Set("Authorization", "Bearer "+token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		return errors.New("relay transport failed")
	}
	defer r.Body.Close()
	if r.StatusCode != http.StatusOK {
		return fmt.Errorf("relay HTTP %d", r.StatusCode)
	}
	return nil
}

// SecondWayWorks asks the relay whether an alarm would arrive. It writes none.
func SecondWayWorks(ctx context.Context, relay, token string) error {
	if relay == "" {
		return errors.New("this ntfy has no second way")
	}
	ctx, cancel := context.WithTimeout(ctx, 2*secondWayTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", relay+"/health", nil)
	if err != nil {
		return errors.New("invalid relay URL")
	}
	req.Header.Set("Authorization", "Bearer "+token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		return errors.New("relay transport failed")
	}
	defer r.Body.Close()
	if r.StatusCode != http.StatusOK {
		return fmt.Errorf("relay HTTP %d", r.StatusCode)
	}
	return nil
}

// SendWithSecondWay sends to ntfy as Send does, and returns what Send returns.
// Nothing of the second way changes that: a caller that tries again until ntfy
// takes the message still does. Only when ntfy has not taken it after `patience`,
// or refuses it, the relay gets a copy. The attempt at ntfy goes on meanwhile.
//
// `patience` is short because callers give the whole command 30 seconds, which
// is also how long an attempt at a dead machine takes.
func SendWithSecondWay(ctx context.Context, c *Client, in SendInput, relay string, patience time.Duration, say func(string)) (string, error) {
	type result struct {
		seq string
		err error
	}
	sent := make(chan result, 1)
	go func() {
		seq, err := c.Send(ctx, in)
		sent <- result{seq, err}
	}()
	if relay == "" {
		r := <-sent
		return r.seq, r.err
	}
	timer := time.NewTimer(patience)
	defer timer.Stop()
	first, answered := result{}, false
	select {
	case first = <-sent:
		answered = true
	case <-timer.C:
	}
	if answered && first.err == nil {
		return first.seq, nil
	}
	handed := make(chan struct{})
	go func() {
		defer close(handed)
		// A fault of the second way ends here.
		defer func() { _ = recover() }()
		if err := HandOver(context.Background(), relay, c.Token, Alarm{in.Name, in.Summary, in.Body}); err != nil {
			say("the second way did not take it either: " + err.Error())
		} else {
			say("the second way has a copy")
		}
	}()
	if !answered {
		first = <-sent
		if first.err == nil {
			return first.seq, nil
		}
	}
	<-handed
	return first.seq, first.err
}
