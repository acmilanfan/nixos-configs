package state

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestSaveKeepsPeerWithCursorAndUsesPrivateTemp(t *testing.T) {
	path := filepath.Join(t.TempDir(), ".state.json")
	for file, data := range map[string]string{
		path:          `{"peer":"channel:41","last_message_id":7}`,
		path + ".tmp": "another writer",
	} {
		if err := os.WriteFile(file, []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	s, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	s.LastMessageID++
	if err := s.Save(path); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var saved struct {
		Peer string `json:"peer"`
		Last int    `json:"last_message_id"`
	}
	if err := json.Unmarshal(data, &saved); err != nil || saved.Peer != "channel:41" || saved.Last != 8 {
		t.Errorf("saved state = %s, %v", data, err)
	}
	if b, err := os.ReadFile(path + ".tmp"); err != nil || string(b) != "another writer" {
		t.Errorf("unrelated temp file = %q, %v", b, err)
	}
}

func TestLoadMissingFileReturnsZeroState(t *testing.T) {
	s, err := Load(filepath.Join(t.TempDir(), "nope.json"))
	if err != nil {
		t.Fatalf("Load(missing) = %v, want nil error", err)
	}
	if s.LastMessageID != 0 {
		t.Fatalf("LastMessageID = %d, want 0", s.LastMessageID)
	}
}

func TestSaveThenLoadRoundtrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state.json")
	want := State{LastMessageID: 4242}
	if err := want.Save(path); err != nil {
		t.Fatalf("Save() = %v, want nil", err)
	}
	got, err := Load(path)
	if err != nil {
		t.Fatalf("Load() = %v, want nil", err)
	}
	if got.LastMessageID != 4242 {
		t.Fatalf("roundtrip LastMessageID = %d, want 4242", got.LastMessageID)
	}
}

func TestNewIDsKeepsOnlyIdsAboveLast(t *testing.T) {
	ids := []int{10, 11, 12, 13}
	got := NewIDs(ids, 11)
	want := []int{12, 13}
	if len(got) != len(want) {
		t.Fatalf("NewIDs = %v, want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("NewIDs = %v, want %v", got, want)
		}
	}
}

func TestNewIDsEmptyWhenAllExported(t *testing.T) {
	got := NewIDs([]int{10}, 10)
	if len(got) != 0 {
		t.Fatalf("NewIDs = %v, want empty", got)
	}
}

func TestMaxOfIDs(t *testing.T) {
	if got := Max([]int{7, 42, 9}); got != 42 {
		t.Fatalf("Max = %d, want 42", got)
	}
}

func TestMaxOfEmptyIsZero(t *testing.T) {
	if got := Max(nil); got != 0 {
		t.Fatalf("Max(nil) = %d, want 0", got)
	}
}
