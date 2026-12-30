package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

// An import that was refused says that somebody has a newer vault in a folder
// than the copy that is here. Until this copy is gone or a newer one came, it
// must not become the vault: not by `here`, not by `anyway`, not by its turn.
// The mark names the copy, so a later one is free of it.

func (s *Store) mark() string { return filepath.Join(s.dir, "import-refused.json") }

// Refuse marks the copy that is here. It says whether there is one.
func (s *Store) Refuse() (bool, error) {
	state, _ := s.Get()
	if state.Hash == "" {
		return false, nil
	}
	return true, write(s.mark(), []byte(text(state.Position)))
}

// Refused says why the copy that is here may not start, or nothing.
func (s *Store) Refused() string {
	state, _ := s.Get()
	raw, err := os.ReadFile(s.mark())
	if errors.Is(err, os.ErrNotExist) || state.Hash == "" {
		return ""
	}
	var p Position
	if err == nil && json.Unmarshal(raw, &p) == nil && p != state.Position {
		return ""
	}
	return fmt.Sprintf("an import was refused here because of the copy from %s, so what was to be imported may be newer. "+
		"Stop the keeper, then `leave` and `import` again. Only if nothing was to be imported: rm %s", ago(state.At), s.mark())
}

// errHeld: the vault runs, so an import is a mistake and not a second try.
var errHeld = errors.New("a machine runs the vault")

// mayImport looks at the voters: a vault that they know is not started from a folder.
func mayImport(ctx context.Context, c Config) error {
	voters, err := NewVoters(c)
	if err != nil {
		return err
	}
	defer voters.client.Close()
	view, err := voters.Look(ctx)
	switch {
	case err != nil:
		return fmt.Errorf("the voters do not answer, so nobody knows whether they have a record of the vault: %w", err)
	case view.Holder != nil:
		return fmt.Errorf("%w: %s", errHeld, view.Holder.Host)
	case view.Head != nil:
		return errors.New("the voters have a record of the vault. First stop the keepers on all machines, and then `leave` on each one, until the last one says that the voters have no record")
	}
	return nil
}
