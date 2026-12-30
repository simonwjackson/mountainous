package main

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
)

// leave ends this machine's part in the vault, while its keeper is stopped: for
// a machine that is given up, and on every machine for the way back to a plain
// server. What it keeps would be in the way of a later start: a node that
// Tailscale no longer knows never signs in again, and an old copy or the voters'
// record would refuse the new one. Its files go into a folder beside them;
// nothing is deleted here but the node.
func leave(ctx context.Context, c Config) error {
	lock, err := lockFiles(c.StateDir)
	if err != nil {
		return err
	}
	defer lock.Close()
	voters, err := NewVoters(c)
	if err != nil {
		return err
	}
	defer voters.client.Close()
	forgot, err := voters.Forget(ctx)
	switch {
	case err != nil:
		fmt.Println("The voters do not answer: they keep their record. A later start asks for `anyway` because of it.")
	case forgot:
		fmt.Println("No other machine is ready: the voters have no record of the vault any more.")
	default:
		fmt.Println("Another machine holds the vault or is ready: the voters keep their record.")
	}
	if err := NewFront(c.Front, c.Host, c.Order).Remove(ctx, true); err != nil {
		return err
	}
	entries, err := os.ReadDir(c.StateDir)
	if err != nil {
		return err
	}
	entries = slices.DeleteFunc(entries, func(e os.DirEntry) bool {
		return e.Name() == "lock" || strings.HasPrefix(e.Name(), "left-")
	})
	if len(entries) == 0 {
		fmt.Printf("%s takes no part. No files of it were left to put aside.\n", c.Host)
		return nil
	}
	folder := filepath.Join(c.StateDir, "left-"+time.Now().UTC().Format("20060102-150405"))
	if err := os.Mkdir(folder, 0o700); err != nil {
		return err
	}
	for _, e := range entries {
		if err := os.Rename(filepath.Join(c.StateDir, e.Name()), filepath.Join(folder, e.Name())); err != nil {
			return err
		}
	}
	fmt.Printf("%s no longer takes part. Its files are in %s.\n", c.Host, folder)
	return nil
}

// Forget takes the voters' record away when nobody is left who could need it. The
// number of the last term stays, so that no term comes twice.
func (v *Voters) Forget(ctx context.Context) (bool, error) {
	// Its note stays for a while after the keeper has stopped, and the last one to
	// leave has to see that it is the last.
	if err := v.Unready(ctx); err != nil {
		return false, err
	}
	view, err := v.Look(ctx)
	if err != nil {
		return false, err
	}
	if view.Holder != nil {
		return false, nil
	}
	for host := range view.Ready {
		if host != v.host {
			return false, nil
		}
	}
	_, err = v.commit(ctx, []clientv3.Cmp{at(v.key("holder"), 0), at(v.key("term"), view.termAt)},
		clientv3.OpDelete(v.key("head")), clientv3.OpDelete(v.key("want")))
	return err == nil, err
}
