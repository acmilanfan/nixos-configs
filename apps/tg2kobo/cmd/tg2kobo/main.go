package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"

	"github.com/gotd/td/tg"

	"tg2kobo/internal/atomicfile"
	"tg2kobo/internal/book"
	"tg2kobo/internal/epub"
	"tg2kobo/internal/mount"
	"tg2kobo/internal/render"
	"tg2kobo/internal/state"
	"tg2kobo/internal/telegram"
)

func defaultOut() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return "tg2kobo-books"
	}
	return filepath.Join(home, "Documents", "tg2kobo")
}

func defaultSession() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return "tg2kobo-session.json"
	}
	return filepath.Join(home, ".local", "share", "tg2kobo", "session.json")
}

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "tg2kobo:", err)
	os.Exit(1)
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func credentials() (int, string, error) {
	idStr := os.Getenv("TG_API_ID")
	hash := os.Getenv("TG_API_HASH")
	if idStr == "" || hash == "" {
		return 0, "", fmt.Errorf("set TG_API_ID and TG_API_HASH (get them at https://my.telegram.org/apps)")
	}
	id, err := strconv.Atoi(idStr)
	if err != nil {
		return 0, "", fmt.Errorf("TG_API_ID must be numeric: %w", err)
	}
	return id, hash, nil
}

// Only a successful copy removes an entry, even if the source cannot
// currently be found or read.
func flushPending(out string, pending, candidates []string) (remaining []string) {
	dir, ok := mount.Find(candidates)
	if !ok {
		return pending
	}
	for _, name := range pending {
		dst, err := mount.CopyTo(filepath.Join(out, name), dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "copy %s failed: %v\n", name, err)
			remaining = append(remaining, name)
			continue
		}
		fmt.Printf("copied %s -> %s\n", name, dst)
	}
	return remaining
}

// writeBook returns the name relative to the output directory.
func writeBook(dir string, m render.Message) (string, error) {
	name := book.FilenameFor(m)
	b := epub.Book{
		Title:    book.TitleFor(m),
		Author:   "tg2kobo",
		Chapters: []epub.Chapter{book.ChapterFor(m)},
	}
	err := atomicfile.Write(filepath.Join(dir, name), func(w io.Writer) error {
		return epub.Write(w, b)
	})
	return name, err
}

func main() {
	var (
		inbox   = flag.String("inbox", envOr("TG2KOBO_INBOX", "Kobo Inbox"), "title of the Telegram chat/channel used as inbox")
		out     = flag.String("out", defaultOut(), "directory for generated EPUBs and state file")
		session = flag.String("session", defaultSession(), "path of the Telegram session file")
		login   = flag.Bool("login", false, "perform interactive login and exit")
		noCopy  = flag.Bool("no-copy", false, "build the EPUB but do not copy to a mounted Kobo")
		adopt   = flag.String("adopt-legacy", "", "confirm the resolved chat:ID or channel:ID for pre-upgrade state")
	)
	flag.Parse()

	appID, appHash, err := credentials()
	if err != nil {
		fatal(err)
	}

	ctx := context.Background()
	client := telegram.NewClient(appID, appHash, *session)

	if *login {
		err = client.Run(ctx, true, func(api *tg.Client) error { return nil })
		if err != nil {
			fatal(err)
		}
		return
	}

	fetch := func(st *state.State) ([]render.Message, error) {
		var msgs []render.Message
		err := client.Run(ctx, false, func(api *tg.Client) error {
			peer, err := telegram.FindInbox(ctx, api, *inbox)
			if err != nil {
				return err
			}
			msgs, err = telegram.FetchInbox(ctx, api, peer, st, *adopt)
			return err
		})
		return msgs, err
	}
	candidates := mount.DefaultCandidates
	if *noCopy {
		candidates = nil
	}
	if err := runExport(*out, fetch, candidates); err != nil {
		fatal(err)
	}
}

func runExport(out string, fetch func(*state.State) ([]render.Message, error), candidates func() []string) error {
	lock, err := state.Lock(out)
	if err != nil {
		return err
	}
	defer lock.Close()

	statePath := filepath.Join(out, ".state.json")
	st, err := state.Load(statePath)
	if err != nil {
		return err
	}
	previousPeer := st.Peer
	msgs, err := fetch(&st)
	if err != nil {
		return err
	}

	// Messages arrive oldest first; state only ever advances past
	// messages whose book was actually written, so a failure midway
	// keeps the progress made so far and retries the rest next run.
	for _, m := range msgs {
		name, err := writeBook(out, m)
		if err != nil {
			if serr := st.Save(statePath); serr != nil {
				fmt.Fprintln(os.Stderr, "tg2kobo: save state:", serr)
			}
			return fmt.Errorf("message %d: %w", m.ID, err)
		}
		fmt.Printf("built %s\n", filepath.Join(out, name))
		if !slices.Contains(st.Pending, name) {
			st.Pending = append(st.Pending, name)
		}
		if m.ID > st.LastMessageID {
			st.LastMessageID = m.ID
		}
	}
	// Publish the cursor and queue together before touching the device.
	// An interrupted delivery can now be retried from this checkpoint.
	if len(msgs) > 0 || previousPeer != st.Peer {
		if err := st.Save(statePath); err != nil {
			return err
		}
	}
	if len(msgs) > 0 {
		fmt.Printf("%d new message(s) exported\n", len(msgs))
	}
	if len(st.Pending) == 0 {
		fmt.Println("nothing new in the inbox; nothing pending for the Kobo")
		return nil
	}
	if candidates == nil {
		fmt.Printf("-no-copy set: %d book(s) left queued in the output dir\n", len(st.Pending))
		return nil
	}

	remaining := flushPending(out, st.Pending, candidates())
	if len(remaining) != len(st.Pending) {
		st.Pending = remaining
		if err := st.Save(statePath); err != nil {
			return err
		}
	}
	if len(st.Pending) > 0 {
		fmt.Printf("%d book(s) still queued — plug in the Kobo and re-run to copy\n", len(st.Pending))
	}
	return nil
}
