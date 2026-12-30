package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

// Position orders the states of the vault. Within one term there is one
// writer, so a higher Seq has everything that a lower one has.
type Position struct {
	Term, Seq int64
	// Made up anew for every term. Two machines that were started by hand, or
	// voters that lost their memory, can give one number twice.
	ID string `json:",omitempty"`
}

func (p Position) same(o Position) bool { return p.Term == o.Term && p.ID == o.ID }

// Covers says that nothing of `head` is missing here. A copy of another term
// never covers it, also not one of a later term that somebody started by hand.
func (p Position) Covers(head Position) bool { return p.same(head) && p.Seq >= head.Seq }

func (p Position) After(o Position) bool {
	return p.Term > o.Term || p.Term == o.Term && p.Seq > o.Seq
}

// State describes one copy of the vault: the database and the files beside it.
type State struct {
	Position
	// The terms that this state comes from, each with its last state in it.
	Line    []Position
	Version string
	Hash    string
	Files   map[string]string
	At      time.Time
	DB      string
}

// Has says that everything of p is in this state: it is p, or was made from it.
func (s State) Has(p Position) bool {
	return s.Covers(p) || slices.ContainsFunc(s.Line, func(l Position) bool { return l.Covers(p) })
}

// Store keeps one machine's files:
//
//	copy.json, copy/    the newest complete state this machine knows; the files
//	                    beside the database lie in copy/by-sum, by their contents
//	live-TERM/          what Vaultwarden works on while this machine holds the vault
//	aside/              data that differs from what the others have; never deleted
type Store struct {
	dir   string
	mu    sync.Mutex
	state State
	data  []byte
	kept  func(name string)
}

func NewStore(dir string) *Store {
	for _, sub := range []string{"copy/by-sum", "aside"} {
		if err := os.MkdirAll(filepath.Join(dir, sub), 0o700); err != nil {
			panic(err)
		}
	}
	return ReadStore(dir)
}

// ReadStore makes nothing: root reads a copy with it, and a folder of root's
// would lock the keeper out.
func ReadStore(dir string) *Store {
	s := &Store{dir: dir}
	if raw, err := os.ReadFile(filepath.Join(dir, "copy.json")); err == nil {
		var state State
		if err := json.Unmarshal(raw, &state); err != nil {
			panic(err)
		}
		data, err := os.ReadFile(filepath.Join(dir, "copy", state.DB))
		// A copy that is not what it says is no copy.
		if err == nil && sum(data) == state.Hash {
			s.state, s.data = state, data
		}
	}
	return s
}

func newID() string {
	raw := make([]byte, 8)
	_, _ = rand.Read(raw)
	return hex.EncodeToString(raw)
}

func sum(data []byte) string {
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:])
}

func lines(s string) []string {
	return slices.DeleteFunc(strings.Split(s, "\n"), func(l string) bool { return strings.TrimSpace(l) == "" })
}

func (s *Store) Get() (State, []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state, s.data
}

// write puts a file on the disk whole, and safe from a loss of power.
func write(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".new-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err == nil {
		err = os.Rename(f.Name(), path)
	}
	if err == nil {
		var d *os.File
		if d, err = os.Open(filepath.Dir(path)); err == nil {
			err = d.Sync()
			d.Close()
		}
	}
	return err
}

var errOlder = errors.New("this machine has a newer copy")

// Put replaces the copy. A state that this copy comes from is refused. A copy
// that has something the new line of states never saw goes aside first.
func (s *Store) Put(state State, data []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if sum(data) != state.Hash {
		return errors.New("the copy is damaged")
	}
	if s.state.Hash != "" && s.state.Position != state.Position && s.state.Has(state.Position) {
		return errOlder
	}
	if missing := s.Missing(state.Files); len(missing) > 0 {
		return fmt.Errorf("the copy lacks the file %s", missing[0])
	}
	if s.state.Hash != "" && s.state.Hash != state.Hash && (!state.Has(s.state.Position) || s.state.Position == state.Position) {
		name, err := s.setAside()
		if err != nil {
			return err
		}
		say("kept aside: aside/%s has changes that the vault does not have", name)
		// The folder it worked on holds the same change, and is told already.
		told, _ := filepath.Glob(filepath.Join(s.dir, "aside", fmt.Sprintf("live-%d-*", s.state.Term)))
		if s.kept != nil && len(told) == 0 {
			go s.kept(name)
		}
	}
	old := s.state.DB
	state.DB = fmt.Sprintf("db-%d-%d.sqlite3", state.Term, state.Seq)
	if err := write(filepath.Join(s.dir, "copy", state.DB), data); err != nil {
		return err
	}
	if err := write(filepath.Join(s.dir, "copy.json"), []byte(text(state))); err != nil {
		return err
	}
	if old != "" && old != state.DB {
		_ = os.Remove(filepath.Join(s.dir, "copy", old))
	}
	s.state, s.data = state, data
	return nil
}

// setAside keeps the present copy for good, as a folder that Vaultwarden could
// start from. It never writes over one that is there.
func (s *Store) setAside() (string, error) {
	base := fmt.Sprintf("copy-%d-%d", s.state.Term, s.state.Seq)
	name := base
	for n := 2; ; n++ {
		have, err := os.ReadFile(filepath.Join(s.dir, "aside", name, "db.sqlite3"))
		if errors.Is(err, os.ErrNotExist) {
			break
		}
		if err != nil {
			return "", err
		}
		if sum(have) == s.state.Hash {
			return name, nil
		}
		name = fmt.Sprintf("%s-%d", base, n)
	}
	folder := filepath.Join(s.dir, "aside", name)
	for file, want := range s.state.Files {
		if strings.HasPrefix(file, "certs/") {
			continue
		}
		content, err := s.read(want)
		if err != nil {
			say("aside/%s: the file %s is not there: %v", name, file, err)
			continue
		}
		if err := write(filepath.Join(folder, file), content); err != nil {
			return "", err
		}
	}
	return name, write(filepath.Join(folder, "db.sqlite3"), s.data)
}

func (s *Store) file(want string) string { return filepath.Join(s.dir, "copy/by-sum", want) }

// read gives the file with these contents. The contents are the name, so a file
// that changes, such as a renewed certificate, never changes a copy from before.
func (s *Store) read(want string) ([]byte, error) {
	if len(want) != 2*sha256.Size || !filepath.IsLocal(want) {
		return nil, errors.New("no sum")
	}
	content, err := os.ReadFile(s.file(want))
	if err == nil && sum(content) != want {
		err = errors.New("the file is damaged")
	}
	return content, err
}

// goodName lets through what Vaultwarden keeps beside the database, and no path out.
func goodName(name string) bool {
	return filepath.IsLocal(name) && name == filepath.Clean(name) &&
		(strings.HasPrefix(name, "attachments/") || strings.HasPrefix(name, "sends/") ||
			strings.HasPrefix(name, "certs/") || strings.HasPrefix(name, "rsa_key") && !strings.Contains(name, "/"))
}

func (s *Store) PutFile(name, want string, data []byte) error {
	if !goodName(name) || sum(data) != want {
		return errors.New("refused")
	}
	if _, err := s.read(want); err == nil {
		return nil
	}
	return write(s.file(want), data)
}

func (s *Store) Missing(files map[string]string) []string {
	var missing []string
	for name, want := range files {
		if _, err := s.read(want); err != nil {
			missing = append(missing, name)
		}
	}
	return missing
}

// Live is the folder Vaultwarden works on, with what was last known to be safe.
type Live struct {
	store   *Store
	dir     string
	certs   string
	scanned map[string]scan
}

type scan struct {
	size int64
	at   time.Time
	hash string
}

// Open makes a fresh folder from the copy. It never reuses one from before.
func (s *Store) Open(term int64, certs string) (*Live, error) {
	state, data := s.Get()
	if state.Hash == "" {
		return nil, errors.New("there is no copy")
	}
	l := &Live{store: s, dir: filepath.Join(s.dir, fmt.Sprintf("live-%d", term)), certs: certs, scanned: map[string]scan{}}
	if err := os.Mkdir(l.dir, 0o700); err != nil {
		return nil, err
	}
	for name, want := range state.Files {
		content, err := s.read(want)
		if err != nil {
			return nil, err
		}
		target := filepath.Join(l.dir, name)
		if rest, ok := strings.CutPrefix(name, "certs/"); ok {
			target = filepath.Join(certs, rest)
		}
		if err := write(target, content); err != nil {
			return nil, err
		}
	}
	if err := l.confirm(); err != nil {
		return nil, err
	}
	return l, write(filepath.Join(l.dir, "db.sqlite3"), data)
}

// confirm remembers the last state that the others have, to tell after a crash
// whether this folder has more.
func (l *Live) confirm() error {
	state, _ := l.store.Get()
	next := l.dir + ".next"
	_ = os.Remove(next)
	if err := os.Link(filepath.Join(l.store.dir, "copy", state.DB), next); err != nil {
		return err
	}
	return os.Rename(next, l.dir+".safe")
}

// forgetKey deletes the key that signs logins.
func (l *Live) forgetKey() error {
	keys, err := filepath.Glob(filepath.Join(l.dir, "rsa_key*"))
	for _, key := range keys {
		err = errors.Join(err, os.Remove(key))
	}
	return err
}

// Token changes with every commit: it is the head of SQLite's WAL index, which
// counts the changes. Vaultwarden keeps its database in WAL mode.
func (l *Live) Token() string {
	f, err := os.Open(filepath.Join(l.dir, "db.sqlite3-shm"))
	if err != nil {
		return "none"
	}
	defer f.Close()
	head := make([]byte, 48)
	if _, err := io.ReadFull(f, head); err != nil {
		return "none"
	}
	return hex.EncodeToString(head)
}

// Files lists the files beside the database. Their contents never change under
// one name, so each is read once.
func (l *Live) Files() (map[string]string, error) {
	files := map[string]string{}
	add := func(root, prefix string) error {
		return filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			if err != nil || !entry.Type().IsRegular() {
				return err
			}
			rest, _ := filepath.Rel(root, path)
			name := filepath.Join(prefix, rest)
			if !goodName(name) {
				return nil
			}
			info, err := entry.Info()
			if err != nil {
				return err
			}
			known := l.scanned[name]
			if known.hash == "" || known.size != info.Size() || !known.at.Equal(info.ModTime()) {
				content, err := os.ReadFile(path)
				if err != nil {
					return err
				}
				known = scan{size: info.Size(), at: info.ModTime(), hash: sum(content)}
				if len(l.store.Missing(map[string]string{name: known.hash})) > 0 {
					if err := l.store.PutFile(name, known.hash, content); err != nil {
						return err
					}
				}
				l.scanned[name] = known
			}
			files[name] = known.hash
			return nil
		})
	}
	if err := add(l.dir, ""); err != nil {
		return nil, err
	}
	if l.certs != "" {
		if err := add(l.certs, "certs"); err != nil {
			return nil, err
		}
	}
	return files, nil
}

// Snapshot is one moment of the live database, by SQLite's online backup.
func (l *Live) Snapshot(ctx context.Context) ([]byte, error) {
	return snapshot(ctx, filepath.Join(l.dir, "db.sqlite3"))
}

func snapshot(ctx context.Context, db string) ([]byte, error) {
	out := db + ".snapshot"
	defer os.Remove(out)
	_ = os.Remove(out)
	message, err := exec.CommandContext(ctx, "sqlite3", "-bail", db, ".timeout 10000", ".backup '"+out+"'").CombinedOutput()
	if err != nil {
		return nil, fmt.Errorf("sqlite3: %w: %s", err, message)
	}
	return os.ReadFile(out)
}

// dump is the content of a database without its layout.
func (s *Store) dump(ctx context.Context, data []byte) (string, error) {
	file := filepath.Join(s.dir, "dump.sqlite3")
	defer func() {
		for _, end := range []string{"", "-wal", "-shm"} {
			_ = os.Remove(file + end)
		}
	}()
	if err := write(file, data); err != nil {
		return "", err
	}
	out, err := exec.CommandContext(ctx, "sqlite3", "-bail", file, ".dump").Output()
	return sum(out), err
}

// PutAside looks at folders from an earlier time as holder. One that has what
// was never confirmed is kept; the others go. None of them is ever started.
func (s *Store) PutAside(ctx context.Context) ([]string, error) {
	folders, err := filepath.Glob(filepath.Join(s.dir, "live-*"))
	if err != nil {
		return nil, err
	}
	var kept []string
	for _, folder := range folders {
		if info, err := os.Stat(folder); err != nil || !info.IsDir() {
			continue
		}
		safe := folder + ".safe"
		data, errA := snapshot(ctx, filepath.Join(folder, "db.sqlite3"))
		confirmed, errB := os.ReadFile(safe)
		same := errA == nil && errB == nil
		if same {
			a, errA := s.dump(ctx, data)
			b, errB := s.dump(ctx, confirmed)
			same = errA == nil && errB == nil && a == b
		}
		if same {
			err = os.RemoveAll(folder)
		} else {
			name := filepath.Base(folder) + "-" + time.Now().UTC().Format("20060102-150405")
			kept = append(kept, name)
			err = os.Rename(folder, filepath.Join(s.dir, "aside", name))
		}
		if err != nil {
			return kept, err
		}
		_ = os.Remove(safe)
	}
	return kept, nil
}

// Tidy takes away databases that a killed keeper left beside the copy. Only for
// the keeper that has the lock.
func (s *Store) Tidy() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state.DB == "" {
		return
	}
	// Until 2026-12-30 the files had their own names here.
	for name, want := range s.state.Files {
		if old, err := os.ReadFile(filepath.Join(s.dir, "copy/files", name)); err == nil && sum(old) == want {
			if err := s.PutFile(name, want, old); err != nil {
				say("old files: %v", err)
			}
		}
	}
	found, _ := filepath.Glob(filepath.Join(s.dir, "copy", "db-*"))
	more, _ := filepath.Glob(filepath.Join(s.dir, "copy", ".new-*"))
	for _, path := range append(found, more...) {
		if filepath.Base(path) != s.state.DB {
			_ = os.Remove(path)
		}
	}
}

// Export writes the copy into an empty folder that Vaultwarden could start
// from: the backup on the machine that has the password for it.
func (s *Store) Export(folder string) error {
	state, data := s.Get()
	if state.Hash == "" {
		return errors.New("there is no whole copy")
	}
	for name, want := range state.Files {
		if strings.HasPrefix(name, "certs/") {
			continue
		}
		content, err := s.read(want)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		if err := write(filepath.Join(folder, name), content); err != nil {
			return err
		}
	}
	return write(filepath.Join(folder, "db.sqlite3"), data)
}

// Import makes the first copy from a folder that Vaultwarden could start from.
func (s *Store) Import(folder, version string) error {
	if state, _ := s.Get(); state.Hash != "" {
		return errors.New("there is a copy already")
	}
	data, err := snapshot(context.Background(), filepath.Join(folder, "db.sqlite3"))
	if err != nil {
		return err
	}
	l := &Live{store: s, dir: folder, scanned: map[string]scan{}}
	files, err := l.Files()
	if err != nil {
		return err
	}
	return s.Put(State{Position: Position{0, 1, newID()}, Version: version, Hash: sum(data), Files: maps.Clone(files), At: time.Now()}, data)
}
