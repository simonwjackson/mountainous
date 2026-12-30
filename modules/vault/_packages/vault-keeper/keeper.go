package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
	"go.uber.org/zap"
)

const (
	// How long a move may take before the others may go first again.
	wantSeconds = 60
	// A machine that could not start the vault lets the others try.
	restAfterFailure = 2 * time.Minute
)

func say(format string, args ...any) { fmt.Fprintf(os.Stderr, format+"\n", args...) }

// Keeper waits, and holds the vault when it is this machine's turn.
type Keeper struct {
	config Config
	store  *Store
	voters *Voters
	front  *Front
	peers  []*Peer

	// receive holds it for reading; to become the holder takes it for writing.
	role  sync.RWMutex
	holds bool

	mu       sync.Mutex
	term     *Term
	view     *View
	viewAt   time.Duration
	wroteAt  time.Duration
	entry    entry
	ordered  bool // `vault here` without the voters, in this life of the keeper
	joined   bool
	rest     time.Duration
	byHand   bool
	anyway   bool
	told     map[string]bool
	lease    clientv3.LeaseID
	leaseAt  time.Duration
	quiet    time.Duration
	standing time.Duration // since when nobody holds the vault
	commands chan struct{}
}

func NewKeeper(c Config) *Keeper {
	return &Keeper{
		config: c, store: NewStore(c.StateDir), front: NewFront(c.Front, c.Host, c.Order),
		told: map[string]bool{}, commands: make(chan struct{}, 1),
	}
}

func (k *Keeper) busy() bool { return k.holds }

func (k *Keeper) setHolds(on bool) {
	k.role.Lock()
	k.holds = on
	k.role.Unlock()
}

// alert tells Simon's phone. It never waits for it.
func (k *Keeper) alert(summary, body string) {
	say("alert: %s: %s", summary, body)
	if k.config.Notify == "" {
		return
	}
	go func() {
		for try := 0; try < 20; try++ {
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			err := exec.CommandContext(ctx, k.config.Notify, k.config.AlertPrefix+summary, k.config.AlertPrefix+body).Run()
			cancel()
			if err == nil {
				return
			}
			time.Sleep(time.Minute)
		}
	}()
}

// once alerts one time until `clear` with the same key.
func (k *Keeper) once(key, summary, body string) {
	k.mu.Lock()
	was := k.told[key]
	k.told[key] = true
	k.mu.Unlock()
	if !was {
		k.alert(summary, body)
	}
}

func (k *Keeper) clear(key string) { k.mu.Lock(); delete(k.told, key); k.mu.Unlock() }

func (k *Keeper) handFile() string { return filepath.Join(k.config.StateDir, "by-hand") }
func (k *Keeper) seenFile() string { return filepath.Join(k.config.StateDir, "seen.json") }

// Seen is what the voters last said and when, for a start without them.
type Seen struct {
	Term int64
	Head *Head
	At   time.Time
}

func (k *Keeper) seen() Seen {
	var s Seen
	if raw, err := os.ReadFile(k.seenFile()); err == nil {
		_ = json.Unmarshal(raw, &s)
	}
	return s
}

func (k *Keeper) saw(view *View) {
	k.mu.Lock()
	old, since := k.view, boot()-k.wroteAt
	k.view, k.viewAt = view, boot()
	k.mu.Unlock()
	if old != nil && old.term == view.term && since < time.Minute &&
		(view.Head == nil || old.Head != nil && old.Head.rev == view.Head.rev) {
		return
	}
	was := k.seen()
	now := Seen{max(was.Term, view.term), view.Head, time.Now()}
	if now.Head == nil {
		now.Head = was.Head // Voters that lost their memory do not take this machine's.
	}
	if err := write(k.seenFile(), []byte(text(now))); err != nil {
		say("cannot write: %v", err)
		return
	}
	k.mu.Lock()
	k.wroteAt = boot()
	k.mu.Unlock()
}

func (k *Keeper) Run(ctx context.Context) error {
	// One keeper for these files. A second would believe that the first is dead.
	lock, err := os.OpenFile(filepath.Join(k.config.StateDir, "lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return errors.New("another keeper runs with these files")
	}
	k.store.kept = func(name string) {
		k.alert("The password vault has changes that were set aside",
			fmt.Sprintf("%s has changes that the running vault does not have, in %s/aside/%s. Somebody may have been told that they are saved. Nothing was deleted, and nothing brings them back by itself. The runbook says how to look at them: \"Changes were set aside\".", k.config.Host, k.config.StateDir, name))
	}
	k.store.Tidy()
	k.sweep(ctx)

	secure, err := tlsConfig(k.config)
	if err != nil {
		return err
	}
	outgoing := secure.Clone()
	client, err := clientv3.New(clientv3.Config{
		Endpoints: k.config.Voters, TLS: outgoing, DialTimeout: 3 * time.Second,
		DialKeepAliveTime: 5 * time.Second, DialKeepAliveTimeout: 3 * time.Second,
		PermitWithoutStream: true, Logger: zap.NewNop(),
	})
	if err != nil {
		return err
	}
	defer client.Close()
	k.voters = &Voters{client, "/" + k.config.Instance + "/", k.config.Host}

	peerServer := &http.Server{Handler: k.Receiver(), TLSConfig: secure, ReadHeaderTimeout: 10 * time.Second}
	go k.listen(ctx, func() error {
		l, err := net.Listen("tcp", k.config.PeerListen)
		if err != nil {
			return err
		}
		return peerServer.ServeTLS(l, "", "")
	})
	defer peerServer.Close()
	for host, address := range k.config.Peers {
		if host == k.config.Host {
			continue
		}
		p := &Peer{
			host: host, url: "https://" + address, wake: make(chan struct{}, 1), moved: func() {},
			client: &http.Client{Transport: &http.Transport{
				TLSClientConfig: secure.Clone(), MaxIdleConnsPerHost: 2, IdleConnTimeout: 5 * time.Minute,
				DialContext: (&net.Dialer{Timeout: 3 * time.Second, KeepAlive: 5 * time.Second}).DialContext,
			}},
		}
		k.peers = append(k.peers, p)
	}

	_ = os.Remove(k.config.Socket)
	control, err := net.Listen("unix", k.config.Socket)
	if err != nil {
		return err
	}
	if err := os.Chmod(k.config.Socket, 0o660); err != nil {
		return err
	}
	controls := &http.Server{Handler: k.Control()}
	go func() { _ = controls.Serve(control) }()
	defer controls.Close()

	defer k.front.Close()
	go k.join(ctx)
	go k.watchdog()
	tell("READY=1")

	for ctx.Err() == nil {
		if _, err := os.Stat(k.handFile()); err == nil {
			k.holdByHand(ctx)
		} else {
			k.wait(ctx)
		}
		select {
		case <-ctx.Done():
		case <-k.commands:
		case <-time.After(time.Second):
		}
	}
	return nil
}

func (k *Keeper) listen(ctx context.Context, serve func() error) {
	for ctx.Err() == nil {
		if err := serve(); err != nil && ctx.Err() == nil {
			say("the copies' door: %v", err)
		}
		time.Sleep(2 * time.Second)
	}
}

func (k *Keeper) join(ctx context.Context) {
	for ctx.Err() == nil {
		err := k.front.Join(ctx)
		if err == nil {
			k.mu.Lock()
			k.joined = true
			k.mu.Unlock()
			return
		}
		say("no node in Tailscale yet: %v", err)
		select {
		case <-ctx.Done():
		case <-time.After(15 * time.Second):
		}
	}
}

// watchdog tells systemd that all is well, unless this machine holds the vault
// longer than it may. Then systemd kills the keeper and Vaultwarden with it.
func (k *Keeper) watchdog() {
	for {
		k.mu.Lock()
		term := k.term
		k.mu.Unlock()
		if term == nil || term.alive() {
			tell("WATCHDOG=1")
		}
		time.Sleep(time.Second)
	}
}

// sweep looks at what an earlier life as the holder left.
func (k *Keeper) sweep(ctx context.Context) {
	kept, err := k.store.PutAside(ctx)
	if err != nil {
		say("old files: %v", err)
	}
	for _, name := range kept {
		k.store.kept(name)
	}
}

// older says whether version a is before b.
func older(a, b string) bool {
	x, y := strings.Split(a, "."), strings.Split(b, ".")
	for i := range max(len(x), len(y)) {
		var m, n int
		if i < len(x) {
			m, _ = strconv.Atoi(x[i])
		}
		if i < len(y) {
			n, _ = strconv.Atoi(y[i])
		}
		if m != n {
			return m < n
		}
	}
	return false
}

// outdated says why this machine's Vaultwarden may not open the vault. No
// command goes past this: an older one could damage what a newer one wrote.
func (k *Keeper) outdated(state State, head *Head) string {
	newest := state.Version
	if head != nil && older(newest, head.Version) {
		newest = head.Version
	}
	if older(k.config.Server.Version, newest) {
		return fmt.Sprintf("Vaultwarden %s on %s is older than the vault, which %s has written. Update this machine first", k.config.Server.Version, k.config.Host, newest)
	}
	return ""
}

func able(r Ready, head *Head) bool {
	return head == nil || r.Covers(head.Position) && !older(r.Version, head.Version)
}

// turn says whether it is this machine's turn, or why not.
func (k *Keeper) turn(view *View, mine Ready) string {
	if view.Head == nil {
		return "the voters have no record of the vault, so nobody knows which copy is the newest. Type `vault here` on the machine that has it"
	}
	if !able(mine, view.Head) {
		return "its copy lacks changes, or its Vaultwarden is older than the vault"
	}
	if view.Want != nil && view.Want.To != k.config.Host {
		return "the vault moves to " + view.Want.To
	}
	if view.Want != nil {
		return ""
	}
	for _, host := range k.config.Order {
		if host == k.config.Host {
			return ""
		}
		if r, ok := view.Ready[host]; ok && able(r, view.Head) {
			return host + " comes first"
		}
	}
	return "this machine is not on the list"
}

// ready keeps this machine's note at the voters.
func (k *Keeper) ready(ctx context.Context, view *View, mine Ready) error {
	if k.lease == 0 || boot()-k.leaseAt > 5*time.Second {
		if k.lease != 0 && k.voters.Renew(ctx, k.lease) != nil {
			k.lease = 0
		}
		if k.lease == 0 {
			lease, err := k.voters.Lease(ctx, 15)
			if err != nil {
				return err
			}
			k.lease = lease
		}
		k.leaseAt = boot()
	}
	if have, ok := view.Ready[k.config.Host]; !ok || have != mine {
		return k.voters.SetReady(ctx, k.lease, mine)
	}
	return nil
}

func (k *Keeper) wait(ctx context.Context) {
	view, err := k.voters.Look(ctx)
	if err != nil {
		if k.quiet == 0 {
			k.quiet = boot()
			say("the voters do not answer: %v", err)
		} else if boot()-k.quiet > 3*time.Minute {
			k.once("voters", "The password vault's voters do not answer",
				fmt.Sprintf("%s has not reached them for 3 minutes. If the vault is down too: type `vault here` on aka.", k.config.Host))
		}
		return
	}
	k.quiet = 0
	k.clear("voters")
	k.saw(view)
	k.mu.Lock()
	joined, resting, anyway := k.joined, boot() < k.rest, k.anyway
	k.mu.Unlock()
	state, _ := k.store.Get()
	if !joined || resting || state.Hash == "" {
		return
	}
	mine := Ready{state.Position, k.config.Server.Version}
	// Only a machine that could take the name says that it is ready: the ones
	// after it wait for it.
	before := view.Holder != nil && view.Holder.Host == k.config.Host
	shut := k.shut(ctx, before || view.Holder == nil)
	if shut != "" {
		if _, ok := view.Ready[k.config.Host]; ok {
			say("not ready: %s", shut)
			_ = k.voters.Unready(ctx)
		}
	} else if err := k.ready(ctx, view, mine); err != nil {
		say("cannot say that this machine is ready: %v", err)
		return
	}
	if view.Holder != nil {
		k.runs()
		if before {
			// From an earlier life of this machine. The lock and the cgroup say
			// that it is over. Only now, when the others know that it is ready:
			// else the next one takes the vault.
			_ = k.voters.Release(ctx, view.Holder)
		}
		return
	}
	if shut != "" && !anyway {
		k.standstill(shut)
		return
	}
	why := k.turn(view, mine)
	if why != "" && !anyway {
		k.standstill(why)
		return
	}
	if !anyway {
		away, err := k.front.Stopped(ctx)
		if err != nil {
			k.standstill(err.Error())
			return
		}
		if away {
			k.standstill("somebody started the vault by hand on another machine")
			return
		}
	}
	k.hold(ctx, view, false, anyway)
}

// entry is what Tailscale last said about this machine's way in.
type entry struct {
	at  time.Duration
	why string
}

// shut says why this machine could not take the name in Tailscale. It asks once
// a minute, and all the time while nobody holds the vault.
func (k *Keeper) shut(ctx context.Context, now bool) string {
	good := time.Minute
	if now {
		good = 3 * time.Second
	} else if k.entry.why != "" {
		good = 10 * time.Second
	}
	if k.entry.at != 0 && boot()-k.entry.at < good {
		return k.entry.why
	}
	away, err := k.front.Stopped(ctx)
	k.entry = entry{at: boot()}
	if err != nil {
		k.entry.why = err.Error()
	} else if away {
		k.entry.why = "somebody started the vault by hand on another machine"
	}
	return k.entry.why
}

// standstill tells Simon when nobody holds the vault for a while. The machine
// says it for itself, so more than one can.
func (k *Keeper) standstill(why string) {
	k.mu.Lock()
	if k.standing == 0 {
		k.standing = boot()
	}
	since := boot() - k.standing
	k.mu.Unlock()
	if since > 3*time.Minute {
		k.once("down", "The password vault does not run",
			fmt.Sprintf("Nobody has held it for 3 minutes. %s does not start it: %s. `vault status` shows more.", k.config.Host, why))
	}
}

// runs forgets a standstill.
func (k *Keeper) runs() {
	k.mu.Lock()
	k.standing = 0
	k.mu.Unlock()
	k.clear("down")
}

// hold takes the vault and runs it until it moves, ends or is lost.
func (k *Keeper) hold(ctx context.Context, view *View, byHand, anyway bool) {
	k.setHolds(true)
	defer func() {
		k.mu.Lock()
		k.term, k.lease, k.anyway = nil, 0, false
		k.mu.Unlock()
		k.sweep(context.Background())
		k.setHolds(false)
	}()
	// Again, now that no copy can come in between.
	state, data := k.store.Get()
	t := newTerm(k, state, data)
	t.byHand = byHand
	sent := boot()
	var known *Head
	if view != nil {
		known = view.Head
	}
	if why := k.outdated(state, known); why != "" {
		say("%s", why)
		return
	}
	if byHand {
		t.number = max(k.seen().Term, state.Term) + 1000
	} else {
		if !anyway && !able(Ready{state.Position, k.config.Server.Version}, view.Head) {
			return
		}
		lease, err := k.voters.Lease(ctx, k.config.Lease)
		if err != nil {
			say("no lease: %v", err)
			return
		}
		var head *Head
		if anyway {
			head = &Head{Position: Position{ID: t.id}, Version: k.config.Server.Version, On: []string{k.config.Host}, At: time.Now()}
		}
		holder, err := k.voters.Claim(ctx, view, lease, max(state.Term, k.seen().Term)+1, head)
		if err != nil {
			say("another machine was faster, or the voters went away: %v", err)
			return
		}
		t.holder, t.lease, t.number = holder, lease, holder.Term
	}
	k.mu.Lock()
	k.term = t
	k.mu.Unlock()
	k.runs()
	t.gate.until.Store(int64(sent + time.Duration(k.config.Stop)*time.Second))
	say("this machine holds the vault now, term %d", t.number)
	err := t.run(ctx, byHand || anyway)
	if err != nil {
		say("this machine no longer holds the vault: %v", err)
		if !t.served() {
			k.mu.Lock()
			k.rest = boot() + restAfterFailure
			k.mu.Unlock()
			k.once("start", "The password vault did not start on "+k.config.Host, err.Error())
		}
	} else {
		k.clear("start")
	}
}

// holdByHand runs the vault without the voters. Tailscale is the judge then:
// `vault here` cut the others off there and gave this machine the name.
func (k *Keeper) holdByHand(ctx context.Context) {
	k.mu.Lock()
	joined, resting, ordered := k.joined, boot() < k.rest, k.ordered
	k.mu.Unlock()
	if !joined || resting {
		return
	}
	k.mu.Lock()
	k.ordered = false
	k.mu.Unlock()
	if !ordered {
		// This keeper started again, perhaps before the order was carried out.
		// Another machine may have the vault since.
		mine, err := k.front.Mine(ctx)
		if err != nil {
			say("started by hand before, and Tailscale does not answer: %v", err)
			return
		}
		if !mine {
			say("started by hand before, and another machine has the vault now")
			_ = os.Remove(k.handFile())
			return
		}
	}
	k.hold(ctx, nil, true, false)
}
