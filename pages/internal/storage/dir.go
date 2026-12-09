package storage

import (
	"context"
	"errors"
	"io/fs"
	"os"
)

// Dir is a store on a directory. Files are opened through os.Root, so neither a key
// nor a symbolic link in the tree reaches outside it.
type Dir struct{ root string }

// NewDir returns a store on dir. The directory need not exist yet: in development the
// app creates it with its first upload.
func NewDir(dir string) *Dir { return &Dir{root: dir} }

// Open implements Store.
func (d *Dir) Open(_ context.Context, key string) (Object, error) {
	f, err := os.OpenInRoot(d.root, key)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) || errors.Is(err, fs.ErrPermission) || isEscape(err) {
			return Object{}, ErrNotFound
		}
		return Object{}, err
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return Object{}, err
	}
	if info.IsDir() {
		f.Close()
		return Object{}, ErrIsDir
	}
	if !info.Mode().IsRegular() {
		f.Close()
		return Object{}, ErrNotFound
	}
	return Object{Body: f, Size: info.Size()}, nil
}

// isEscape is os.Root's refusal of a path that leaves the root ("path escapes from
// parent"), which has no exported error value.
func isEscape(err error) bool {
	var pe *fs.PathError
	return errors.As(err, &pe) && pe.Err != nil && pe.Err.Error() == "path escapes from parent"
}
