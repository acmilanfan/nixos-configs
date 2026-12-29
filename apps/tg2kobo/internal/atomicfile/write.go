// Package atomicfile publishes complete files with a same-directory rename.
package atomicfile

import (
	"io"
	"os"
	"path/filepath"
)

// Write leaves any existing destination in place until the replacement
// has been written, synced and closed successfully.
func Write(path string, write func(io.Writer) error) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".tg2kobo-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err := write(f); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
