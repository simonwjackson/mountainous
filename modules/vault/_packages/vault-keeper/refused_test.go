package main

import (
	"testing"
	"time"
)

func TestARefusedImportHoldsBackOnlyTheCopyThatWasThere(t *testing.T) {
	s := NewStore(t.TempDir())
	if marked, err := s.Refuse(); marked || err != nil || s.Refused() != "" {
		t.Fatal("without a copy there is nothing to hold back", marked, err)
	}
	put := func(p Position) {
		t.Helper()
		data := []byte(p.ID)
		if err := s.Put(State{Position: p, Version: "1.0.0", Hash: sum(data), At: time.Now()}, data); err != nil {
			t.Fatal(err)
		}
	}
	put(Position{0, 1, "first"})
	if s.Refused() != "" {
		t.Fatal("nothing was refused yet")
	}
	if marked, err := s.Refuse(); !marked || err != nil {
		t.Fatal(marked, err)
	}
	if s.Refused() == "" || ReadStore(s.dir).Refused() == "" {
		t.Fatal("the copy may start, although an import was refused")
	}
	put(Position{1, 1, "later"})
	if why := s.Refused(); why != "" {
		t.Fatal("a later copy is held back too: ", why)
	}
}
