package main

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

const (
	// A restart or an update of a machine takes less.
	missingFor = 6 * time.Minute
	aloneFor   = 5 * time.Minute
	failingFor = time.Minute
)

// watch looks at what nobody would notice while the vault answers. It goes by
// the clock: what is wrong stays wrong also when nobody saves anything.
func (t *Term) watch(ctx context.Context) {
	k := t.k
	since := map[string]time.Duration{}
	check := func(key string, good bool, limit time.Duration, summary, body string) {
		if good {
			delete(since, key)
			k.clear(key)
			return
		}
		if since[key] == 0 {
			since[key] = boot()
		}
		if boot()-since[key] >= limit {
			k.once(key, summary, body)
		}
	}
	for turn := 0; ; turn++ {
		select {
		case <-ctx.Done():
			return
		case <-time.After(10 * time.Second):
		}
		t.publishing.Lock()
		now, byHand := t.state.Position, t.byHand
		t.publishing.Unlock()

		fresh, anybody := map[string]bool{}, false
		for _, p := range k.peers {
			has, _ := p.Has()
			fresh[p.host] = has.Covers(now)
			anybody = anybody || fresh[p.host]
		}
		check("alone", anybody, aloneFor, "New passwords are on one machine only",
			fmt.Sprintf("For 5 minutes no other machine has taken the newest changes from %s. The vault works. If %s is lost now, they are lost. `vault status` shows more.", k.config.Host, k.config.Host))
		k.mu.Lock()
		view := k.view
		k.mu.Unlock()
		for _, p := range k.peers {
			ready := false
			if view != nil {
				_, ready = view.Ready[p.host]
			}
			// When nobody has them, one message is enough.
			check("late "+p.host, !anybody || fresh[p.host] && (ready || byHand), missingFor,
				"A stand-in for the password vault has no fresh copy: "+p.host,
				fmt.Sprintf("%s has been away or behind for 6 minutes. The vault works on %s, with one stand-in less. `vault status` shows more.", p.host, k.config.Host))
		}

		full := errors.New("changes cannot be made safe")
		if from := t.failing.Load(); from == 0 || int64(boot())-from < int64(failingFor) {
			full = nil
		}
		check("publish", full == nil, 0, "The password vault cannot save",
			fmt.Sprintf("For a minute no change on %s could be made safe, so apps do not hear that anything is saved. See `journalctl -u vault-keeper-%s`.", k.config.Host, k.config.Instance))
		if turn%6 != 0 {
			continue
		}
		_, data := k.store.Get()
		err := k.probe(len(data))
		if err != nil {
			say("cannot write a test file: %v", err)
		}
		check("disk", err == nil, failingFor, "The password vault cannot save",
			fmt.Sprintf("%s cannot write to its disk: %v. The vault can be read, but new passwords are not saved.", k.config.Host, err))
		if byHand {
			continue
		}
		for i, endpoint := range k.config.Voters {
			name := endpoint
			if i < len(k.config.VoterNames) {
				name = k.config.VoterNames[i]
			}
			check("voter "+name, k.voters.Answers(ctx, endpoint), missingFor, "A voter of the password vault is away: "+name,
				fmt.Sprintf("%s has not answered for 6 minutes. The vault works. When one more voter goes, it stops until somebody types `vault here`.", name))
		}
	}
}

// probe writes as much as the next change will need. Vaultwarden itself only
// answers with an error that looks like any other.
func (k *Keeper) probe(size int) error {
	path := filepath.Join(k.config.StateDir, "probe")
	defer os.Remove(path)
	data := make([]byte, max(size, 1<<20))
	_, _ = rand.Read(data)
	return write(path, data)
}
