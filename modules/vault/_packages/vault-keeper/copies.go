package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"slices"
	"sync"
	"time"
)

const pageSize = 4096

// Offer is what a holder sends: a state, and the pages of its database that
// differ from the copy that the receiver has.
type Offer struct {
	State State
	Base  string
	Size  int
}

func difference(base, data []byte) []byte {
	var out bytes.Buffer
	for at := 0; at < len(data); at += pageSize {
		page := data[at:min(at+pageSize, len(data))]
		if at+len(page) <= len(base) && bytes.Equal(page, base[at:at+len(page)]) {
			continue
		}
		_ = binary.Write(&out, binary.BigEndian, uint32(at/pageSize))
		out.Write(page)
	}
	return out.Bytes()
}

func apply(base []byte, size int, pages []byte) ([]byte, error) {
	if size < 0 || size > 1<<30 {
		return nil, errors.New("strange size")
	}
	data := make([]byte, size)
	copy(data, base)
	for len(pages) > 0 {
		if len(pages) < 4 {
			return nil, io.ErrUnexpectedEOF
		}
		at := int(binary.BigEndian.Uint32(pages)) * pageSize
		pages = pages[4:]
		if at >= size {
			return nil, errors.New("a page after the end")
		}
		length := min(pageSize, size-at)
		if len(pages) < length {
			return nil, io.ErrUnexpectedEOF
		}
		copy(data[at:], pages[:length])
		pages = pages[length:]
	}
	return data, nil
}

func tlsConfig(c Config) (*tls.Config, error) {
	pair, err := tls.LoadX509KeyPair(c.Cert, c.Key)
	if err != nil {
		return nil, err
	}
	ca, err := os.ReadFile(c.CA)
	if err != nil {
		return nil, err
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(ca) {
		return nil, errors.New("no certificate in the CA file")
	}
	return &tls.Config{
		Certificates: []tls.Certificate{pair}, RootCAs: pool, ClientCAs: pool,
		ClientAuth: tls.RequireAndVerifyClientCert, MinVersion: tls.VersionTLS13,
	}, nil
}

// Receiver takes copies from the other keepers. It never writes to the live
// folder. Only a machine that may hold the vault can send.
func (k *Keeper) Receiver() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /have", func(w http.ResponseWriter, r *http.Request) {
		state, _ := k.store.Get()
		_, _ = io.WriteString(w, text(state))
	})
	mux.HandleFunc("PUT /file", func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(io.LimitReader(r.Body, 1<<30))
		if err == nil {
			err = k.store.PutFile(r.URL.Query().Get("name"), r.URL.Query().Get("sum"), data)
		}
		answer(w, err)
	})
	mux.HandleFunc("POST /copy", func(w http.ResponseWriter, r *http.Request) {
		answer(w, k.receive(r, r.TLS.PeerCertificates[0].Subject.CommonName))
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.TLS == nil || len(r.TLS.PeerCertificates) == 0 ||
			!slices.Contains(k.config.Order, r.TLS.PeerCertificates[0].Subject.CommonName) {
			http.Error(w, "no keeper", http.StatusForbidden)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func answer(w http.ResponseWriter, err error) {
	if err != nil {
		http.Error(w, err.Error(), http.StatusConflict)
	}
}

// rightful says whether a line of states that lacks changes of this machine may
// take their place (they go aside). Only the holder's may.
func (k *Keeper) rightful(ctx context.Context, sender string, mine, theirs State) bool {
	view, err := k.voters.Look(ctx)
	if err != nil {
		return theirs.Term > mine.Term
	}
	return view.Holder != nil && view.Holder.Host == sender && view.Holder.Term == theirs.Term
}

func (k *Keeper) receive(r *http.Request, sender string) error {
	body, err := io.ReadAll(io.LimitReader(r.Body, 1<<30))
	if err != nil {
		return err
	}
	head, pages, found := bytes.Cut(body, []byte("\n"))
	var offer Offer
	if err := json.Unmarshal(head, &offer); err != nil || !found {
		return errors.New("no offer")
	}
	k.role.RLock()
	defer k.role.RUnlock()
	if k.busy() {
		return errors.New("this machine holds the vault itself")
	}
	state, base := k.store.Get()
	if offer.Base == "" {
		base = nil
	} else if offer.Base != state.Hash {
		return errors.New("another base")
	}
	if state.Hash != "" && !offer.State.Has(state.Position) && !state.Has(offer.State.Position) &&
		!k.rightful(r.Context(), sender, state, offer.State) {
		return errors.New("this machine has other changes, and the voters do not say that the sender holds the vault")
	}
	data, err := apply(base, offer.Size, pages)
	if err != nil {
		return err
	}
	return k.store.Put(offer.State, data)
}

// Peer sends the newest state to one other machine, and only the newest: when
// several changes come while one is on its way, they go together.
type Peer struct {
	host   string
	url    string
	client *http.Client
	mu     sync.Mutex
	next   *State
	data   []byte
	wake   chan struct{}
	has    Position
	well   bool
	failed bool
	moved  func()
}

func (p *Peer) Send(state State, data []byte) {
	p.mu.Lock()
	p.next, p.data = &state, data
	p.mu.Unlock()
	select {
	case p.wake <- struct{}{}:
	default:
	}
}

func (p *Peer) Has() (Position, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.has, p.well
}

// Hope says whether it is worth to wait for this machine.
func (p *Peer) Hope() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return !p.failed
}

func (p *Peer) Run(ctx context.Context, store *Store) {
	pause := time.Duration(0)
	for {
		select {
		case <-ctx.Done():
			return
		case <-p.wake:
		case <-time.After(5 * time.Second):
		}
		p.mu.Lock()
		state, data, has := p.next, p.data, p.has
		p.mu.Unlock()
		if state == nil || has == state.Position {
			continue
		}
		err := p.push(ctx, store, *state, data)
		p.mu.Lock()
		if was := p.well; was != (err == nil) {
			say("copies to %s: %v", p.host, err)
		}
		p.well, p.failed = err == nil, err != nil
		if err == nil {
			p.has = state.Position
			pause = 0
		}
		p.mu.Unlock()
		p.moved()
		if err != nil {
			pause = min(pause+500*time.Millisecond, 3*time.Second)
			select {
			case <-ctx.Done():
				return
			case <-time.After(pause):
			}
			select {
			case p.wake <- struct{}{}:
			default:
			}
		}
	}
}

func (p *Peer) do(ctx context.Context, method, path string, body []byte) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second+time.Duration(len(body)>>17)*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, method, p.url+path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	response, err := p.client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	out, err := io.ReadAll(io.LimitReader(response.Body, 1<<24))
	if err == nil && response.StatusCode != http.StatusOK {
		err = fmt.Errorf("%s: %s", response.Status, bytes.TrimSpace(out))
	}
	return out, err
}

func (p *Peer) push(ctx context.Context, store *Store, state State, data []byte) error {
	raw, err := p.do(ctx, http.MethodGet, "/have", nil)
	if err != nil {
		return err
	}
	var have State
	if err := json.Unmarshal(raw, &have); err != nil {
		return err
	}
	if have.Position == state.Position && have.Hash == state.Hash {
		return nil
	}
	for name, want := range state.Files {
		if have.Files[name] == want {
			continue
		}
		content, err := store.read(want)
		if err != nil {
			return err
		}
		if _, err := p.do(ctx, http.MethodPut, "/file?name="+url.QueryEscape(name)+"&sum="+want, content); err != nil {
			return err
		}
	}
	offer := Offer{State: state, Size: len(data)}
	base := p.known(have.Hash)
	if base != nil {
		offer.Base = have.Hash
	}
	_, err = p.do(ctx, http.MethodPost, "/copy", append([]byte(text(offer)+"\n"), difference(base, data)...))
	if err == nil {
		p.remember(state.Hash, data)
	}
	return err
}

// The last database that this peer took, so that the next one is a difference.
var bases sync.Map

type base struct {
	hash string
	data []byte
}

func (p *Peer) known(hash string) []byte {
	if b, ok := bases.Load(p.host); ok && hash != "" && b.(base).hash == hash {
		return b.(base).data
	}
	return nil
}

func (p *Peer) remember(hash string, data []byte) { bases.Store(p.host, base{hash, data}) }
