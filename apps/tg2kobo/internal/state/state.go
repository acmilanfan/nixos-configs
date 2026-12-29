package state

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"syscall"

	"tg2kobo/internal/atomicfile"
)

type State struct {
	Peer          string   `json:"peer,omitempty"`
	LastMessageID int      `json:"last_message_id"`
	Pending       []string `json:"pending,omitempty"`
}

// Lock serializes the whole load/export/deliver transaction. Keep the
// lock file in place: renaming .state.json must not release the lock.
func Lock(dir string) (*os.File, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(filepath.Join(dir, ".state.lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, fmt.Errorf("cannot lock output directory %s: %w", dir, err)
	}
	return f, nil
}

// BindPeer must run before using the cursor. Legacy exports always wrote
// books directly under -out but saved the entire (possibly relative) path.
func (s *State) BindPeer(peer, adopt string) error {
	if s.Peer != "" && s.Peer != peer {
		return fmt.Errorf("output belongs to %s, resolved %s; use a different -out", s.Peer, peer)
	}
	legacy := s.Peer == "" && (s.LastMessageID != 0 || len(s.Pending) != 0)
	if legacy && adopt != peer {
		return fmt.Errorf("legacy state has no inbox ID; if it belongs to %s, retry with -adopt-legacy %s; otherwise use a different -out", peer, peer)
	}
	if !legacy && adopt != "" {
		return fmt.Errorf("no legacy state to adopt; omit -adopt-legacy")
	}
	var names []string
	for _, path := range s.Pending {
		name := filepath.Base(path)
		if filepath.Ext(name) != ".epub" || (!legacy && name != path) {
			return fmt.Errorf("invalid queued book %q", path)
		}
		if !slices.Contains(names, name) {
			names = append(names, name)
		}
	}
	s.Peer, s.Pending = peer, names
	return nil
}

func Load(path string) (State, error) {
	data, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return State{}, nil
	}
	if err != nil {
		return State{}, err
	}
	var s State
	if err := json.Unmarshal(data, &s); err != nil {
		return State{}, err
	}
	return s, nil
}

func (s State) Save(path string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return atomicfile.Write(path, func(w io.Writer) error {
		_, err := w.Write(append(data, '\n'))
		return err
	})
}

func NewIDs(ids []int, last int) []int {
	var out []int
	for _, id := range ids {
		if id > last {
			out = append(out, id)
		}
	}
	return out
}

func Max(ids []int) int {
	m := 0
	for _, id := range ids {
		if id > m {
			m = id
		}
	}
	return m
}
