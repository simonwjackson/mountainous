package notifysync_test

import (
	"context"
	"errors"
	"path/filepath"
	"slices"
	"testing"
	"time"

	ns "github.com/simonwjackson/mountainous/notify-sync"
)

func TestVaultReconnect(t *testing.T) {
	base := ntfyServer(t)
	c, err := ns.NewClient(base, base, "", "")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	state := filepath.Join(t.TempDir(), "state")
	send := func(name string) {
		if _, err := c.Send(ctx, ns.SendInput{Name: name, Summary: "TEST: vault"}); err != nil {
			t.Fatal(err)
		}
	}
	// Set the initial watermark even if the network is down.
	offline, stop := context.WithCancel(ctx)
	stop()
	_ = c.ForwardVault(offline, state, nil)
	send("vault-watch-other")
	if _, err := c.Publish(ctx, ns.Payload(ns.Item{Host: "vault-watch", Seq: "desktop", Summary: "TEST: vault"}, base, "")); err != nil {
		t.Fatal(err)
	}
	send("vault-watch")
	send("vault-backup-unzen")
	unavailable := errors.New("Denial not ready")
	var got []string
	err = c.ForwardVault(ctx, state, func(i ns.Item) error {
		if i.Host == "vault-backup-unzen" {
			return unavailable
		}
		got = append(got, i.Host)
		return nil
	})
	if !errors.Is(err, unavailable) {
		t.Fatal(err)
	}
	send("vault-backup-aka")
	send("vault-pull-yakushi")
	send("vault-pull-other")
	send("vault-backup-yari")
	_ = c.ForwardVault(ctx, state, func(i ns.Item) error {
		got = append(got, i.Host)
		if i.Host == "vault-backup-yari" {
			cancel()
		}
		return nil
	})
	if !slices.Equal(got, []string{"vault-watch", "vault-backup-unzen", "vault-backup-aka", "vault-pull-yakushi", "vault-backup-yari"}) {
		t.Fatalf("delivered %v", got)
	}
}
