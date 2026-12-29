package notifysync

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"slices"
	"strconv"
	"time"
)

// checks.vault-alerts wants every host of the vault in it.
var vaultSenders = []string{
	"vault-watch",
	"vault-backup-aka",
	"vault-backup-unzen",
	"vault-backup-yari",
	"vault-pull-aka",
	"vault-pull-yakushi",
	"vault-keeper-aka",
	"vault-keeper-yari",
	"vault-keeper-fuji",
	"vault-keeper-unzen",
}

func vaultAlert(m Message) bool {
	if m.Topic != Topic || m.Event != "message" || m.ID == "" {
		return false
	}
	meta := m.metadata()
	return meta.Agent && slices.Contains(vaultSenders, meta.Host)
}

type vaultState struct {
	Cursor string
	Seen   map[string]int64
}

// ForwardVault opens the stream before catching up. Only ordered cache reads
// advance the cursor: live messages can arrive out of order or before insert.
func (c *Client) ForwardVault(ctx context.Context, path string, show func(Item) error) error {
	s := vaultState{strconv.FormatInt(time.Now().Unix(), 10), make(map[string]int64)}
	save := func() error {
		data, err := json.Marshal(s)
		if err != nil {
			return err
		}
		if err := os.WriteFile(path+".tmp", data, 0600); err != nil {
			return err
		}
		return os.Rename(path+".tmp", path)
	}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		err = save()
	} else if err == nil {
		err = json.Unmarshal(data, &s)
	}
	if err != nil {
		return err
	}
	deliver := func(m Message) error {
		if _, seen := s.Seen[m.ID]; seen || !vaultAlert(m) {
			return nil
		}
		if err := show(m.Remote(0)); err != nil {
			return err
		}
		s.Seen[m.ID] = m.Expires
		return save()
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	// ntfy sends keepalives even when idle. Drop a silent socket after sleep.
	const idle = 2 * time.Minute
	timer := time.AfterFunc(idle, cancel)
	defer timer.Stop()
	return c.stream(ctx, Topic, func(m Message) error {
		timer.Reset(idle)
		if m.Event != "open" {
			return deliver(m)
		}
		batch, err := c.Poll(ctx, Topic, s.Cursor)
		if err != nil {
			return err
		}
		for _, event := range batch {
			if err := deliver(event); err != nil {
				return err
			}
			s.Cursor = event.ID
		}
		for id, expires := range s.Seen {
			if expires > 0 && expires < time.Now().Unix()-86400 {
				delete(s.Seen, id)
			}
		}
		return save()
	})
}
