package mount

import (
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"tg2kobo/internal/atomicfile"
)

// Find returns the first existing candidate directory whose base name
// contains "kobo" (case-insensitive).
func Find(candidates []string) (string, bool) {
	for _, c := range candidates {
		st, err := os.Stat(c)
		if err != nil || !st.IsDir() {
			continue
		}
		if strings.Contains(strings.ToLower(filepath.Base(c)), "kobo") {
			return c, true
		}
	}
	return "", false
}

// DefaultCandidates lists the mount roots to scan on the current OS.
func DefaultCandidates() []string {
	switch runtime.GOOS {
	case "darwin":
		return candidatesIn([]string{"/Volumes"})
	case "linux":
		return candidatesIn([]string{"/run/media", "/media"})
	default:
		return nil
	}
}

// candidatesIn lists the entries of every existing root; missing roots
// are skipped.
func candidatesIn(roots []string) []string {
	var out []string
	for _, r := range roots {
		if entries, err := os.ReadDir(r); err == nil {
			for _, e := range entries {
				out = append(out, filepath.Join(r, e.Name()))
			}
		}
	}
	return out
}

// CopyTo stages the book on the Kobo so a failed replay cannot truncate
// a previous copy. Sync and close errors also leave it queued.
func CopyTo(src, dir string) (string, error) {
	in, err := os.Open(src)
	if err != nil {
		return "", err
	}
	defer in.Close()
	dst := filepath.Join(dir, filepath.Base(src))
	err = atomicfile.Write(dst, func(out io.Writer) error {
		_, err := io.Copy(out, in)
		return err
	})
	if err != nil {
		return "", err
	}
	return dst, nil
}
