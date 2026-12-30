package main

import (
	"context"
	"encoding/json"
	"errors"
	"slices"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
	"go.uber.org/zap"
)

// errNotHolder: the voters say that somebody else holds the vault, or nobody.
var errNotHolder = errors.New("the voters say that this machine does not hold the vault")

type Holder struct {
	Host string
	Term int64
	rev  int64
}

// Head is the newest state that somebody was told is saved.
type Head struct {
	Position
	Version string
	On      []string
	At      time.Time
	rev     int64
}

// Ready is what a machine that waits has.
type Ready struct {
	Position
	Version string
}

// Want names the machine that shall hold the vault next.
type Want struct {
	To  string
	rev int64
}

// View is everything the voters know, read at one moment by a majority.
type View struct {
	Holder *Holder
	Head   *Head
	Want   *Want
	Ready  map[string]Ready
	term   int64
	termAt int64
}

// top is the highest term that any machine is known to have.
func (v *View) top() int64 {
	top := v.term
	if v.Head != nil {
		top = max(top, v.Head.Term)
	}
	for _, r := range v.Ready {
		top = max(top, r.Term)
	}
	return top
}

type Voters struct {
	client *clientv3.Client
	prefix string
	host   string
}

func NewVoters(c Config) (*Voters, error) {
	secure, err := tlsConfig(c)
	if err != nil {
		return nil, err
	}
	client, err := clientv3.New(clientv3.Config{
		Endpoints: c.Voters, TLS: secure, DialTimeout: 3 * time.Second,
		DialKeepAliveTime: 5 * time.Second, DialKeepAliveTimeout: 3 * time.Second,
		PermitWithoutStream: true, Logger: zap.NewNop(),
	})
	if err != nil {
		return nil, err
	}
	return &Voters{client, "/" + c.Instance + "/", c.Host}, nil
}

func (v *Voters) key(name string) string { return v.prefix + name }

// Look needs a majority: etcd answers a plain Get only after one has agreed
// that its leader still leads.
func (v *Voters) Look(ctx context.Context) (*View, error) {
	ctx, cancel := context.WithTimeout(clientv3.WithRequireLeader(ctx), 4*time.Second)
	defer cancel()
	response, err := v.client.Get(ctx, v.prefix, clientv3.WithPrefix())
	if err != nil {
		return nil, err
	}
	view := &View{Ready: map[string]Ready{}}
	for _, kv := range response.Kvs {
		var target any
		name := string(kv.Key)[len(v.prefix):]
		switch {
		case name == "holder":
			view.Holder = &Holder{rev: kv.ModRevision}
			target = view.Holder
		case name == "head":
			view.Head = &Head{rev: kv.ModRevision}
			target = view.Head
		case name == "want":
			view.Want = &Want{rev: kv.ModRevision}
			target = view.Want
		case name == "term":
			view.termAt = kv.ModRevision
			target = &view.term
		case len(name) > 6 && name[:6] == "ready/":
			var r Ready
			if json.Unmarshal(kv.Value, &r) == nil {
				view.Ready[name[6:]] = r
			}
			continue
		default:
			continue
		}
		if err := json.Unmarshal(kv.Value, target); err != nil {
			return nil, err
		}
	}
	return view, nil
}

func text(value any) string {
	data, err := json.Marshal(value)
	if err != nil {
		panic(err)
	}
	return string(data)
}

func (v *Voters) commit(ctx context.Context, conditions []clientv3.Cmp, then ...clientv3.Op) (*clientv3.TxnResponse, error) {
	ctx, cancel := context.WithTimeout(clientv3.WithRequireLeader(ctx), 6*time.Second)
	defer cancel()
	response, err := v.client.Txn(ctx).If(conditions...).Then(then...).Commit()
	if err == nil && !response.Succeeded {
		return nil, errNotHolder
	}
	return response, err
}

func at(key string, revision int64) clientv3.Cmp {
	return clientv3.Compare(clientv3.ModRevision(key), "=", revision)
}

// Claim takes the vault if nothing has changed since the view. `least` is the
// lowest term it may get. With a head it also sets that (a start by hand).
func (v *Voters) Claim(ctx context.Context, view *View, lease clientv3.LeaseID, least int64, head *Head) (*Holder, error) {
	holderAt, headAt := int64(0), int64(0)
	if view.Holder != nil {
		holderAt = view.Holder.rev
	}
	if view.Head != nil {
		headAt = view.Head.rev
	}
	holder := &Holder{Host: v.host, Term: max(view.top()+1, least)}
	then := []clientv3.Op{
		clientv3.OpPut(v.key("holder"), text(holder), clientv3.WithLease(lease)),
		clientv3.OpPut(v.key("term"), text(holder.Term)),
		clientv3.OpDelete(v.key("want")),
	}
	if head != nil {
		if head.Term != holder.Term {
			head.Term, head.Seq = holder.Term, 0
		}
		then = append(then, clientv3.OpPut(v.key("head"), text(head)))
	}
	response, err := v.commit(ctx, []clientv3.Cmp{
		at(v.key("holder"), holderAt), at(v.key("head"), headAt), at(v.key("term"), view.termAt),
	}, then...)
	if err != nil {
		return nil, err
	}
	holder.rev = response.Header.Revision
	return holder, nil
}

// Saved writes down that a state is safe. It is the one door that every
// answer to a change goes through: the voters refuse it to a machine that no
// longer holds the vault, whatever that machine believes.
func (v *Voters) Saved(ctx context.Context, holder *Holder, head Head) error {
	head.On = slices.Clone(head.On)
	_, err := v.commit(ctx, []clientv3.Cmp{at(v.key("holder"), holder.rev)}, clientv3.OpPut(v.key("head"), text(head)))
	return err
}

func (v *Voters) Lease(ctx context.Context, seconds int) (clientv3.LeaseID, error) {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	lease, err := v.client.Grant(ctx, int64(seconds))
	if err != nil {
		return 0, err
	}
	return lease.ID, nil
}

func (v *Voters) Renew(ctx context.Context, lease clientv3.LeaseID) error {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	_, err := v.client.KeepAliveOnce(ctx, lease)
	return err
}

func (v *Voters) SetReady(ctx context.Context, lease clientv3.LeaseID, ready Ready) error {
	_, err := v.commit(ctx, nil, clientv3.OpPut(v.key("ready/"+v.host), text(ready), clientv3.WithLease(lease)))
	return err
}

// Unready takes the note back: this machine could not take the vault now.
func (v *Voters) Unready(ctx context.Context) error {
	_, err := v.commit(ctx, nil, clientv3.OpDelete(v.key("ready/"+v.host)))
	return err
}

// Answers asks each voter for itself. A majority hides one that is gone.
func (v *Voters) Answers(ctx context.Context, endpoint string) bool {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	_, err := v.client.Status(ctx, endpoint)
	return err == nil
}

// SetWant asks for a move. It is forgotten after a while, so that a machine
// that does not come cannot keep the vault down.
func (v *Voters) SetWant(ctx context.Context, to string, seconds int) error {
	lease, err := v.Lease(ctx, seconds)
	if err != nil {
		return err
	}
	_, err = v.commit(ctx, nil, clientv3.OpPut(v.key("want"), text(Want{To: to}), clientv3.WithLease(lease)))
	return err
}

// Release gives the vault up. Only the holder itself can.
func (v *Voters) Release(ctx context.Context, holder *Holder) error {
	_, err := v.commit(ctx, []clientv3.Cmp{at(v.key("holder"), holder.rev)}, clientv3.OpDelete(v.key("holder")))
	return err
}
