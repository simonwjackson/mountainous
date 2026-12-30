package main

import (
	"context"
	"errors"
	"maps"
	"net/http"
	"os"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
)

// Term is one time as the holder, from the claim to the end.
type Term struct {
	k      *Keeper
	number int64
	id     string
	byHand bool
	holder *Holder
	lease  clientv3.LeaseID
	live   *Live
	server atomic.Pointer[Server]
	gate   *Gate

	// publishing: one publication at a time, and the change from by hand to voted.
	publishing sync.Mutex
	state      State
	token      string
	saved      Position
	failing    atomic.Int64 // since when no change can be made safe

	mu      sync.Mutex
	asked   int64
	done    int64
	news    chan struct{}
	started bool
	leave   string

	wake chan struct{}
	lost chan struct{}
	once sync.Once
	why  error
}

func newTerm(k *Keeper, state State, _ []byte) *Term {
	t := &Term{
		k: k, id: newID(), state: state, news: make(chan struct{}),
		wake: make(chan struct{}, 1), lost: make(chan struct{}),
	}
	t.gate = NewGate(k.config.Server.Port, k.config.Host, t.safe)
	return t
}

func (t *Term) served() bool { t.mu.Lock(); defer t.mu.Unlock(); return t.started }

// alive is for the watchdog: a few seconds more than the gate, to stop in order.
func (t *Term) alive() bool { return int64(boot()) < t.gate.until.Load()+int64(4*time.Second) }

// lose ends the term at once: no more answers, and Vaultwarden is killed.
func (t *Term) lose(why error) {
	t.once.Do(func() {
		t.gate.closed.Store(true)
		t.why = why
		close(t.lost)
	})
}

func (t *Term) nudge() {
	select {
	case t.wake <- struct{}{}:
	default:
	}
}

func (t *Term) run(outer context.Context, stop bool) error {
	k := t.k
	// Not `outer`: a stop of the keeper shall end the term in order.
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		select {
		case <-t.lost:
			cancel()
		case <-ctx.Done():
		}
	}()
	go t.guard(ctx)
	go t.renew(ctx)

	err := t.start(ctx, stop)
	if err != nil {
		t.lose(err)
	}
	if err == nil {
		say("the vault answers on this machine")
		if t.byHand {
			_ = write(k.handFile(), []byte("running"))
		}
		select {
		case <-t.lost:
		case <-outer.Done():
			t.end(ctx, k.config.Host)
		case <-t.leaving(ctx):
			t.end(ctx, t.target())
		}
	}
	if server := t.server.Load(); server != nil {
		server.Kill()
	}
	select {
	case <-t.lost:
		err = t.why
	default:
	}
	t.publishing.Lock()
	holder := t.holder
	t.publishing.Unlock()
	if holder != nil {
		release, done := context.WithTimeout(context.Background(), 5*time.Second)
		_ = k.voters.Release(release, holder)
		done()
	}
	return err
}

func (t *Term) start(ctx context.Context, stop bool) error {
	k := t.k
	taken := make(chan error, 1)
	go func() { taken <- k.front.Take(ctx, stop) }()
	var err error
	if t.live, err = k.store.Open(t.number, k.front.Certs()); err != nil {
		return err
	}
	server, err := StartServer(ctx, k.config.Server, t.live.dir)
	if err != nil {
		return err
	}
	t.server.Store(server)
	for _, p := range k.peers {
		p.moved = t.nudge
		go p.Run(ctx, k.store)
	}
	if err := t.publish(ctx, false); err != nil {
		return err
	}
	if err := <-taken; err != nil {
		return err
	}
	wait, done := context.WithTimeout(ctx, 20*time.Second)
	defer done()
	listener, err := k.front.Listen(wait)
	if err != nil {
		return err
	}
	door := &http.Server{Handler: t.gate, ReadHeaderTimeout: 10 * time.Second}
	go func() { _ = door.Serve(listener) }()
	go func() { <-ctx.Done(); door.Close() }()
	go t.publisher(ctx)
	go t.watch(ctx)
	t.mu.Lock()
	t.started = true
	t.mu.Unlock()
	return nil
}

// guard needs no network. The watchdog of systemd does the same from outside.
func (t *Term) guard(ctx context.Context) {
	for ctx.Err() == nil {
		if int64(boot()) >= t.gate.until.Load() {
			t.lose(errors.New("no word from the voters for too long"))
			return
		}
		if server := t.server.Load(); server != nil && !t.gate.closed.Load() {
			select {
			case <-server.done:
				t.lose(errors.New("vaultwarden ended by itself"))
				return
			default:
			}
		}
		time.Sleep(100 * time.Millisecond)
	}
}

// renew extends the time in which this machine may believe that it holds the
// vault. It counts from before the question, so it always ends before the lease.
func (t *Term) renew(ctx context.Context) {
	k := t.k
	stop := time.Duration(k.config.Stop) * time.Second
	unnamed, visitor := 0, time.Duration(0)
	allowed := false
	for {
		select {
		case <-ctx.Done():
			return
		case <-time.After(min(stop/6, 4*time.Second)):
		}
		sent := boot()
		if t.byHand {
			mine, err := k.front.Mine(ctx)
			if err == nil && !mine && t.served() {
				t.lose(errors.New("another machine has the name in Tailscale"))
				return
			}
			if err == nil {
				t.gate.until.Store(int64(sent + stop))
			}
			t.vote(ctx)
			continue
		}
		if err := k.voters.Renew(ctx, t.lease); err != nil {
			say("the voters do not answer: %v", err)
			continue
		}
		view, err := k.voters.Look(ctx)
		if err != nil {
			say("the voters do not answer: %v", err)
			continue
		}
		if view.Holder == nil || view.Holder.rev != t.holder.rev {
			t.lose(errNotHolder)
			return
		}
		t.gate.until.Store(int64(sent + stop))
		k.saw(view)
		if !t.served() {
			continue
		}
		if unnamed++; k.front.Named(ctx) {
			unnamed = 0
		}
		if unnamed >= 3 {
			t.lose(errors.New("this machine has not the name in Tailscale"))
			return
		}
		if !allowed {
			allowed = k.front.Allow(ctx) == nil
		}
		if view.Want != nil && view.Want.To != k.config.Host {
			if r, ok := view.Ready[view.Want.To]; ok && !older(r.Version, k.config.Server.Version) {
				t.moveTo(view.Want.To)
			}
		}
		if slices.Contains(k.config.Visitors, k.config.Host) {
			if to := t.home(view); to == "" {
				visitor = 0
			} else if visitor == 0 {
				visitor = boot()
			} else if boot()-visitor > time.Minute {
				t.moveTo(to)
			}
		}
	}
}

// home is the first machine before this one that could take the vault now.
func (t *Term) home(view *View) string {
	for _, host := range t.k.config.Order {
		if host == t.k.config.Host {
			return ""
		}
		// Its note at the voters is always one change behind while people save.
		r, ok := view.Ready[host]
		if !ok || older(r.Version, t.k.config.Server.Version) {
			continue
		}
		for _, p := range t.k.peers {
			if _, well := p.Has(); well && p.host == host {
				return host
			}
		}
	}
	return ""
}

func (t *Term) moveTo(to string) { t.mu.Lock(); t.leave = to; t.mu.Unlock() }

func (t *Term) target() string { t.mu.Lock(); defer t.mu.Unlock(); return t.leave }

func (t *Term) leaving(ctx context.Context) <-chan struct{} {
	out := make(chan struct{})
	go func() {
		for ctx.Err() == nil {
			if t.target() != "" {
				close(out)
				return
			}
			time.Sleep(200 * time.Millisecond)
		}
	}()
	return out
}

// vote gives a vault that was started by hand back to the voters.
func (t *Term) vote(ctx context.Context) {
	k := t.k
	if !t.served() {
		return
	}
	view, err := k.voters.Look(ctx)
	if err != nil {
		return
	}
	if view.Holder != nil {
		say("the voters answer again, and name %s: waiting for that to end", view.Holder.Host)
		return
	}
	t.publishing.Lock()
	defer t.publishing.Unlock()
	sent := boot()
	lease, err := k.voters.Lease(ctx, k.config.Lease)
	if err != nil {
		return
	}
	holder, err := k.voters.Claim(ctx, view, lease, t.number, &Head{
		Position: Position{t.number, t.state.Seq, t.id}, Version: k.config.Server.Version, On: []string{k.config.Host}, At: time.Now(),
	})
	if err != nil {
		return
	}
	if holder.Term != t.number {
		t.number, t.token, t.state.Hash = holder.Term, "", ""
	}
	t.holder, t.lease, t.byHand = holder, lease, false
	t.gate.until.Store(int64(sent + time.Duration(k.config.Stop)*time.Second))
	_ = os.Remove(k.handFile())
	say("the voters answer again and know this machine as the holder, term %d", t.number)
	k.alert("The password vault is back to normal", "The voters answer again. The vault stays on "+k.config.Host+".")
}

func (t *Term) publisher(ctx context.Context) {
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.wake:
		case <-time.After(time.Second):
		}
		t.mu.Lock()
		asked, done := t.asked, t.done
		t.mu.Unlock()
		err := t.publish(ctx, asked > done)
		if errors.Is(err, errNotHolder) {
			t.lose(err)
			return
		}
		if err != nil {
			t.failing.CompareAndSwap(0, int64(boot()))
			if ctx.Err() == nil {
				say("a change is not safe yet: %v", err)
				time.Sleep(200 * time.Millisecond)
				t.nudge()
			}
			continue
		}
		t.failing.Store(0)
		if asked > done {
			t.mu.Lock()
			t.done = asked
			close(t.news)
			t.news = make(chan struct{})
			t.mu.Unlock()
		}
	}
}

// safe returns when all that was written until now is safe.
func (t *Term) safe(ctx context.Context) error {
	t.mu.Lock()
	t.asked++
	mine := t.asked
	t.mu.Unlock()
	t.nudge()
	for {
		t.mu.Lock()
		done, news := t.done, t.news
		t.mu.Unlock()
		if done >= mine {
			return nil
		}
		select {
		case <-news:
		case <-t.lost:
			return t.why
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

// publish makes the newest state safe: here, on another machine, and then in
// the voters' book. Only then may anybody hear that it is saved.
func (t *Term) publish(ctx context.Context, asked bool) error {
	t.publishing.Lock()
	defer t.publishing.Unlock()
	k := t.k
	token := t.live.Token()
	files, err := t.live.Files()
	if err != nil {
		return err
	}
	now := Position{Term: t.number, Seq: 1, ID: t.id}
	if !t.state.same(now) || token != t.token || !maps.Equal(files, t.state.Files) {
		data, err := t.live.Snapshot(ctx)
		if err != nil {
			return err
		}
		// After the database, so that no login names a file that is not there.
		if files, err = t.live.Files(); err != nil {
			return err
		}
		hash := sum(data)
		if !t.state.same(now) || hash != t.state.Hash || !maps.Equal(files, t.state.Files) {
			next := State{
				Position: now, Version: k.config.Server.Version,
				Hash: hash, Files: files, At: time.Now(),
			}
			if t.state.same(now) {
				next.Seq, next.Line = t.state.Seq+1, t.state.Line
			} else {
				next.Line = append(slices.Clone(t.state.Line), t.state.Position)
			}
			if err := k.store.Put(next, data); err != nil {
				return err
			}
			t.state = next
			for _, p := range k.peers {
				p.Send(next, data)
			}
		}
		t.token = token
	}
	if t.saved == t.state.Position {
		return nil
	}
	on := t.wait(ctx)
	if len(on) == 1 && !asked {
		return nil // Nobody waits for it. The next look tries again.
	}
	if t.byHand {
		mine, err := k.front.Mine(ctx)
		if err != nil {
			return err
		}
		if !mine {
			return errNotHolder
		}
	} else if err := k.voters.Saved(ctx, t.holder, Head{Position: t.state.Position, Version: k.config.Server.Version, On: on, At: time.Now()}); err != nil {
		return err
	}
	t.saved = t.state.Position
	if len(on) > 1 {
		return t.live.confirm()
	}
	return nil
}

// wait gives the others a moment to take the newest state and says who has it.
func (t *Term) wait(ctx context.Context) []string {
	until := boot() + 4*time.Second
	for {
		on, hope := []string{t.k.config.Host}, false
		for _, p := range t.k.peers {
			has, _ := p.Has()
			if has.Covers(t.state.Position) {
				on = append(on, p.host)
			}
			hope = hope || p.Hope()
		}
		if len(on) > 1 || !hope || boot() > until || ctx.Err() != nil {
			return on
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// end stops in order: nobody comes in, everything is safe, `to` has it, and
// only then the vault is free.
func (t *Term) end(ctx context.Context, to string) {
	k := t.k
	say("the vault stops here in order, for %s", to)
	t.gate.Close(10 * time.Second)
	t.server.Load().Stop()
	limit := boot() + 15*time.Second
	for boot() < limit && ctx.Err() == nil {
		if err := t.publish(ctx, true); err != nil {
			say("a change is not safe yet: %v", err)
			time.Sleep(200 * time.Millisecond)
			continue
		}
		there := to == k.config.Host
		for _, p := range k.peers {
			has, _ := p.Has()
			there = there || p.host == to && has.Covers(t.state.Position)
		}
		if there {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.publishing.Lock()
	byHand := t.byHand
	t.publishing.Unlock()
	if byHand {
		return // `by-hand` stays: the next start goes on without the voters.
	}
	if err := k.voters.SetWant(ctx, to, wantSeconds); err != nil {
		say("cannot say who comes next: %v", err)
	}
}

// restart ends Vaultwarden and starts it again on the same files. Between the
// two it does what `change` says.
func (t *Term) restart(change func() error) error {
	t.publishing.Lock()
	defer t.publishing.Unlock()
	t.gate.Close(10 * time.Second)
	t.server.Load().Stop()
	var err error
	if change != nil {
		err = change()
	}
	server, failed := StartServer(context.Background(), t.k.config.Server, t.live.dir)
	err = errors.Join(err, failed)
	if err != nil {
		t.lose(err)
		return err
	}
	t.server.Store(server)
	select {
	case <-t.lost:
		server.Kill()
		return t.why
	default:
		t.gate.closed.Store(false)
		return nil
	}
}
