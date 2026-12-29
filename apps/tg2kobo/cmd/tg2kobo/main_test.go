package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"

	"github.com/gotd/td/tg"

	"tg2kobo/internal/mount"
	"tg2kobo/internal/render"
	"tg2kobo/internal/state"
	"tg2kobo/internal/telegram"
)

// Serve one invented message and record the actual history requests.
type inbox struct {
	peer  tg.InputPeerClass
	id    int
	after []int
}

func (i *inbox) MessagesGetHistory(_ context.Context, req *tg.MessagesGetHistoryRequest) (tg.MessagesMessagesClass, error) {
	i.after = append(i.after, req.MinID)
	res := &tg.MessagesMessages{}
	if i.id > req.MinID {
		res.Messages = []tg.MessageClass{&tg.Message{ID: i.id, Message: "Fiction"}}
	}
	return res, nil
}

func (i *inbox) fetch(adopt string) func(*state.State) ([]render.Message, error) {
	return func(st *state.State) ([]render.Message, error) {
		return telegram.FetchInbox(context.Background(), i, i.peer, st, adopt)
	}
}

func loadState(t *testing.T, dir string) state.State {
	t.Helper()
	st, err := state.Load(filepath.Join(dir, ".state.json"))
	if err != nil {
		t.Fatal(err)
	}
	return st
}

func read(t *testing.T, path string) []byte {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func fakeKobo(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "KOBOeReader")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	return dir
}

func TestQueueSurvivesChangedDirectoryAndInaccessibleSource(t *testing.T) {
	root, device := t.TempDir(), fakeKobo(t)
	t.Chdir(root)
	in := &inbox{peer: &tg.InputPeerChannel{ChannelID: 8}, id: 91}
	if err := runExport("books", in.fetch(""), nil); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(root, "books")
	t.Chdir(t.TempDir())
	st := loadState(t, out)
	if len(st.Pending) != 1 || filepath.Base(st.Pending[0]) != st.Pending[0] {
		t.Fatalf("want a single output-relative name, got %q", st.Pending)
	}
	name := st.Pending[0]
	src := filepath.Join(out, name)
	want := read(t, src)
	if err := os.Rename(src, src+".saved"); err != nil {
		t.Fatal(err)
	}
	// A symlink loop forces a temporary lookup failure even as root.
	if err := os.Symlink(name, src); err != nil {
		t.Fatal(err)
	}
	attached := func() []string { return []string{device} }
	if err := runExport(out, in.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	if got := loadState(t, out); got.LastMessageID != 91 || !slices.Equal(got.Pending, st.Pending) {
		t.Fatalf("queue changed on failed lookup: %+v", got)
	}
	if err := os.Rename(src+".saved", src); err != nil {
		t.Fatal(err)
	}
	if err := runExport(out, in.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(device, name)
	if !bytes.Equal(read(t, dst), want) || len(loadState(t, out).Pending) != 0 {
		t.Fatal("retry did not deliver the queued book")
	}
	if err := os.Remove(dst); err != nil {
		t.Fatal(err)
	}
	if err := runExport(out, in.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dst); !os.IsNotExist(err) {
		t.Fatalf("delivered book was replayed: %v", err)
	}
}

func TestRejectOtherPeerBeforeUsingCursor(t *testing.T) {
	out := t.TempDir()
	first := &inbox{peer: &tg.InputPeerChannel{ChannelID: 8, AccessHash: 101}, id: 91}
	if err := runExport(out, first.fetch(""), nil); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(out, ".state.json")
	before := read(t, path)
	for _, peer := range []tg.InputPeerClass{&tg.InputPeerChat{ChatID: 8}, &tg.InputPeerChannel{ChannelID: 9}} {
		other := &inbox{peer: peer, id: 90}
		if err := runExport(out, other.fetch(""), nil); err == nil || len(other.after) != 0 {
			t.Fatalf("another peer used existing state: history after %v, error %v", other.after, err)
		}
		if !bytes.Equal(before, read(t, path)) {
			t.Fatal("mismatch changed state")
		}
	}
	first.peer = &tg.InputPeerChannel{ChannelID: 8, AccessHash: 202}
	first.id = 92
	if err := runExport(out, first.fetch(""), nil); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(first.after, []int{0, 91}) || len(loadState(t, out).Pending) != 2 {
		t.Fatalf("original peer did not resume: %v", first.after)
	}
}

func TestLegacyStateRequiresExplicitMatchingPeer(t *testing.T) {
	out, device := t.TempDir(), fakeKobo(t)
	in := &inbox{peer: &tg.InputPeerChat{ChatID: 42}, id: 17}
	path := filepath.Join(out, ".state.json")
	legacy := fmt.Sprintf(`{"last_message_id":17,"pending":["books/a.epub",%q]}`, filepath.Join(out, "b.epub"))
	if err := os.WriteFile(path, []byte(legacy), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a.epub", "b.epub"} {
		if err := os.WriteFile(filepath.Join(out, name), []byte(name), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	attached := func() []string { return []string{device} }
	for _, adopt := range []string{"", "channel:42", "chat:43"} {
		err := runExport(out, in.fetch(adopt), attached)
		if err == nil || !strings.Contains(err.Error(), "chat:42") || len(in.after) != 0 || string(read(t, path)) != legacy {
			t.Fatalf("unconfirmed migration: %v; requests %v", err, in.after)
		}
	}
	if err := runExport(out, in.fetch("chat:42"), nil); err != nil {
		t.Fatal(err)
	}
	got := loadState(t, out)
	if got.Peer != "chat:42" || got.LastMessageID != 17 || !slices.Equal(got.Pending, []string{"a.epub", "b.epub"}) {
		t.Fatalf("adopted state = %+v", got)
	}
	if err := runExport(out, in.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(in.after, []int{17, 17}) || len(loadState(t, out).Pending) != 0 {
		t.Fatalf("legacy cursor or queue lost: %v", in.after)
	}
	for _, name := range []string{"a.epub", "b.epub"} {
		if string(read(t, filepath.Join(device, name))) != name {
			t.Fatalf("wrong contents for %s", name)
		}
	}
}

func TestLegacyCursorWithoutPendingBooksOrNewMessages(t *testing.T) {
	out := t.TempDir()
	path := filepath.Join(out, ".state.json")
	if err := os.WriteFile(path, []byte(`{"last_message_id":17}`), 0o600); err != nil {
		t.Fatal(err)
	}
	in := &inbox{peer: &tg.InputPeerChannel{ChannelID: 8}, id: 17}
	if err := runExport(out, in.fetch(""), nil); err == nil || len(in.after) != 0 {
		t.Fatalf("used unconfirmed cursor: %v, %v", err, in.after)
	}
	if err := runExport(out, in.fetch("channel:8"), nil); err != nil {
		t.Fatal(err)
	}
	if got := loadState(t, out); got.Peer != "channel:8" || got.LastMessageID != 17 || !slices.Equal(in.after, []int{17}) {
		t.Fatalf("cursor-only migration: %+v, requests %v", got, in.after)
	}
}

func TestFailedCheckpointStopsDelivery(t *testing.T) {
	out := t.TempDir()
	in := &inbox{peer: &tg.InputPeerChat{ChatID: 4}, id: 3}
	fetch := func(st *state.State) ([]render.Message, error) {
		// Make the checkpoint rename fail after loading the initial state.
		if err := os.Mkdir(filepath.Join(out, ".state.json"), 0o700); err != nil {
			t.Fatal(err)
		}
		return in.fetch("")(st)
	}
	err := runExport(out, fetch, func() []string {
		t.Fatal("looked for a device before saving the queue")
		return nil
	})
	if err == nil || !slices.Equal(in.after, []int{0}) {
		t.Fatalf("failed checkpoint: %v, history %v", err, in.after)
	}
}

func TestCheckpointAndLockCoverDeliveryAndReplay(t *testing.T) {
	out, device := t.TempDir(), fakeKobo(t)
	first := &inbox{peer: &tg.InputPeerChat{ChatID: 4}, id: 3}
	second := &inbox{peer: first.peer, id: 4}
	attached := func() []string { return []string{device} }
	var dst string
	interrupt := func() []string {
		st := loadState(t, out)
		if st.LastMessageID != 3 || len(st.Pending) != 1 || st.Peer != "chat:4" {
			t.Fatalf("incomplete checkpoint before delivery: %+v", st)
		}
		if err := runExport(out, second.fetch(""), attached); !errors.Is(err, syscall.EWOULDBLOCK) || len(second.after) != 0 {
			t.Fatalf("second writer entered during delivery: %v, %v", err, second.after)
		}
		// Copy landed, but the exporter received no acknowledgement.
		var err error
		dst, err = mount.CopyTo(filepath.Join(out, st.Pending[0]), device)
		if err != nil {
			t.Fatal(err)
		}
		return nil
	}
	if err := runExport(out, first.fetch(""), interrupt); err != nil {
		t.Fatal(err)
	}
	before := read(t, dst)
	// A failed replay after that interruption must preserve both the
	// successful device copy and the outstanding checkpoint.
	src := filepath.Join(out, filepath.Base(dst))
	if err := os.Rename(src, src+".saved"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(src, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := runExport(out, first.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, read(t, dst)) || !slices.Equal(loadState(t, out).Pending, []string{filepath.Base(dst)}) {
		t.Fatal("failed replay damaged an existing copy or dropped the pending book")
	}
	if err := os.Remove(src); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(src+".saved", src); err != nil {
		t.Fatal(err)
	}
	if err := runExport(out, second.fetch(""), attached); err != nil {
		t.Fatal(err)
	}
	st := loadState(t, out)
	books, err := os.ReadDir(device)
	if err != nil || len(books) != 2 || !bytes.Equal(before, read(t, dst)) || st.LastMessageID != 4 ||
		len(st.Pending) != 0 || !slices.Equal(second.after, []int{3}) {
		t.Fatalf("retry: device %v (%v), state %+v, history %v", books, err, st, second.after)
	}
}
