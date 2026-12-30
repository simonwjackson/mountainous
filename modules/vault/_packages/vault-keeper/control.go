package main

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strings"
	"time"
)

// Control is the socket behind the command `vault`.
func (k *Keeper) Control() http.Handler {
	mux := http.NewServeMux()
	handle := func(path string, f func(context.Context, string, io.Writer) error) {
		mux.HandleFunc("POST "+path, func(w http.ResponseWriter, r *http.Request) {
			var out strings.Builder
			err := f(r.Context(), r.URL.Query().Get("to"), &out)
			if err != nil {
				w.WriteHeader(http.StatusConflict)
				fmt.Fprintf(&out, "%v\n", err)
			}
			_, _ = io.WriteString(w, out.String())
		})
	}
	handle("/status", k.status)
	handle("/move", k.move)
	handle("/here", k.here)
	handle("/restart", k.restart)
	handle("/fresh", k.fresh)
	return mux
}

func (k *Keeper) current() *Term { k.mu.Lock(); defer k.mu.Unlock(); return k.term }

func ago(t time.Time) string { return time.Since(t).Round(time.Second).String() + " ago" }

func (k *Keeper) status(ctx context.Context, _ string, out io.Writer) error {
	t := k.current()
	if t != nil && !(t.served() && t.gate.open()) {
		fmt.Fprintf(out, "%s starts or stops the vault at this moment.\n", k.config.Host)
	} else if t != nil {
		how := ""
		if t.byHand {
			how = ", started by hand, without the voters"
		}
		fmt.Fprintf(out, "%s holds the vault%s.\n", k.config.Host, how)
	}
	state, _ := k.store.Get()
	if state.Hash == "" {
		fmt.Fprintf(out, "%s has no copy.\n", k.config.Host)
	} else {
		fmt.Fprintf(out, "%s has state %d.%d, made %s.\n", k.config.Host, state.Term, state.Seq, ago(state.At))
	}
	view, err := k.voters.Look(ctx)
	if err != nil {
		fmt.Fprintln(out, "The voters do not answer.")
		if t == nil {
			fmt.Fprintf(out, "The vault does not run here. To start it without them: %s here\n", k.config.Front.Name)
		}
		return nil
	}
	if view.Holder != nil {
		fmt.Fprintf(out, "Voters: %s holds the vault, term %d.\n", view.Holder.Host, view.Holder.Term)
	} else {
		fmt.Fprintln(out, "Voters: nobody holds the vault.")
	}
	if view.Head != nil {
		fmt.Fprintf(out, "Newest saved state: %d.%d, %s, on %s.\n", view.Head.Term, view.Head.Seq, ago(view.Head.At), strings.Join(view.Head.On, " and "))
	}
	for _, host := range k.config.Order {
		if view.Holder != nil && view.Holder.Host == host {
			continue
		}
		word := "away"
		if r, ok := view.Ready[host]; ok && able(r, view.Head) {
			word = "ready to take over"
		} else if ok && view.Head != nil && r.Term == view.Head.Term && view.Head.Seq-r.Seq <= 20 && !older(r.Version, view.Head.Version) {
			// People save at this moment, and its note comes about once a second.
			word = "follows, a moment behind"
		} else if ok {
			word = "there, but its copy or its version is behind"
		}
		fmt.Fprintf(out, "  %s: %s\n", host, word)
	}
	return nil
}

func (k *Keeper) move(ctx context.Context, to string, out io.Writer) error {
	if !slices.Contains(k.config.Order, to) {
		return fmt.Errorf("to which machine? One of %s", strings.Join(k.config.Order, ", "))
	}
	view, err := k.voters.Look(ctx)
	if err != nil {
		return fmt.Errorf("the voters do not answer, so nothing can move: %w", err)
	}
	if view.Holder != nil && view.Holder.Host == to {
		fmt.Fprintf(out, "The vault is on %s.\n", to)
		return nil
	}
	if r, ok := view.Ready[to]; !ok || view.Head != nil && older(r.Version, view.Head.Version) {
		return fmt.Errorf("%s is not ready: see `vault status`", to)
	}
	if err := k.voters.SetWant(ctx, to, wantSeconds); err != nil {
		return err
	}
	start := time.Now()
	for time.Since(start) < 150*time.Second {
		if view, err := k.voters.Look(ctx); err == nil && view.Holder != nil && view.Holder.Host == to &&
			view.Head != nil && view.Head.Term == view.Holder.Term {
			fmt.Fprintf(out, "The vault is on %s, after %s.\n", to, time.Since(start).Round(time.Second))
			return nil
		}
		time.Sleep(300 * time.Millisecond)
	}
	return fmt.Errorf("%s did not take the vault: see `vault status`", to)
}

// here brings the vault to this machine. When the voters are away it starts it
// without them. With "anyway" it does so although changes are missing here.
func (k *Keeper) here(ctx context.Context, word string, out io.Writer) error {
	if word != "" && word != "anyway" {
		return fmt.Errorf("usage: vault here [anyway]")
	}
	anyway := word == "anyway"
	for until := boot() + 40*time.Second; ; time.Sleep(200 * time.Millisecond) {
		t := k.current()
		if t == nil {
			break
		}
		if t.served() && t.gate.open() {
			fmt.Fprintf(out, "The vault is on %s already.\n", k.config.Host)
			return nil
		}
		// It starts or stops at this moment: wait for the end of that.
		if boot() > until {
			return fmt.Errorf("the vault on %s neither runs nor stops: journalctl -u vault-keeper-%s", k.config.Host, k.config.Instance)
		}
	}
	state, _ := k.store.Get()
	if state.Hash == "" {
		return fmt.Errorf("%s has no copy of the vault", k.config.Host)
	}
	k.mu.Lock()
	joined := k.joined
	k.mu.Unlock()
	if !joined {
		return fmt.Errorf("%s has no node in Tailscale yet; is it online?", k.config.Host)
	}
	view, err := k.voters.Look(ctx)
	if err == nil && view.Holder != nil {
		return k.move(ctx, k.config.Host, out)
	}
	head := k.seen().Head
	if err == nil {
		head = view.Head
	}
	if !able(Ready{state.Position, k.config.Server.Version}, head) && !anyway {
		return fmt.Errorf("%s lacks changes. Its copy is from %s; the newest change that it knows of was saved %s, on %s.\nTo start all the same: vault here anyway",
			k.config.Host, ago(state.At), ago(head.At), strings.Join(head.On, " and "))
	}
	if err == nil && !anyway {
		// Nobody holds it, and this copy is whole: the usual way.
		if away, err := k.front.Stopped(ctx); err != nil {
			return err
		} else if away {
			return fmt.Errorf("the vault was started by hand on another machine, and that one may have changes that are not here.\nTo start all the same: vault here anyway")
		}
		return k.move(ctx, k.config.Host, out)
	}
	if err == nil {
		k.mu.Lock()
		k.anyway = true
		k.rest = 0
		k.mu.Unlock()
	} else {
		other, err := k.front.Elsewhere(ctx)
		if err != nil {
			return err
		}
		if other != "" {
			return fmt.Errorf("%s has the vault's name and is connected to Tailscale. Try again in two minutes, when it is really gone", other)
		}
		// The others are cut off before anything starts here.
		if err := k.front.Take(ctx, true); err != nil {
			return err
		}
		if err := write(k.handFile(), []byte("new")); err != nil {
			return err
		}
	}
	select {
	case k.commands <- struct{}{}:
	default:
	}
	for start := time.Now(); time.Since(start) < 90*time.Second; time.Sleep(200 * time.Millisecond) {
		if t := k.current(); t != nil && t.served() {
			fmt.Fprintf(out, "The vault runs on %s. No other machine starts it.\n", k.config.Host)
			return nil
		}
	}
	return fmt.Errorf("it did not start: journalctl -u vault-keeper-%s", k.config.Instance)
}

// restart gives Vaultwarden new settings, for `vault-invite`.
func (k *Keeper) restart(ctx context.Context, _ string, out io.Writer) error {
	t := k.current()
	if t == nil || !t.served() {
		return fmt.Errorf("the vault is not on %s", k.config.Host)
	}
	return t.restart()
}

// fresh returns when this machine's copy has all that is saved, whoever holds
// the vault. The backup asks this first: a copy that has fallen behind must
// fail it, and not look like a good day.
func (k *Keeper) fresh(ctx context.Context, _ string, out io.Writer) error {
	why := "the voters do not answer"
	for until := boot() + 30*time.Second; boot() < until && ctx.Err() == nil; time.Sleep(500 * time.Millisecond) {
		if t := k.current(); t != nil {
			if t.served() && t.gate.open() && t.safe(ctx) == nil {
				return nil
			}
			why = "the vault starts or stops here"
			continue
		}
		view, err := k.voters.Look(ctx)
		if err != nil {
			continue
		}
		state, _ := k.store.Get()
		if state.Hash != "" && view.Head != nil && state.Covers(view.Head.Position) {
			return nil
		}
		why = "the copy lacks changes"
	}
	return fmt.Errorf("%s has no fresh copy: %s", k.config.Host, why)
}
