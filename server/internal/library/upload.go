package library

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"unicode"
)

var (
	ErrUploadsDisabled = errors.New("uploads are disabled")
	ErrUploadName      = errors.New("choose an EPUB, CBZ or PDF file with a valid filename")
	ErrUploadFormat    = errors.New("the file could not be opened as an EPUB, CBZ or PDF")
	ErrUploadDuplicate = errors.New("this book already exists in the library")
	ErrUploadConflict  = errors.New("a different file has this name in Uploads; rename it and try again")
)

// Import stages a complete file, then publishes and indexes it under the same
// lock as a scan. The staging folder stays invisible to the scanner.
func (s *Scanner) Import(ctx context.Context, name string, body io.Reader) (string, error) {
	root, ok := s.UploadRoot()
	if !ok {
		return "", ErrUploadsDisabled
	}
	format := formatOf(name)
	if format == "" || !fs.ValidPath(name) || strings.HasPrefix(name, ".") ||
		strings.ContainsAny(name, "/\\") || strings.IndexFunc(name, unicode.IsControl) >= 0 || len(name) > 255 {
		return "", ErrUploadName
	}
	stage, err := os.MkdirTemp(root.Path, ".upload-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(stage)
	source := filepath.Join(stage, name)
	out, err := os.OpenFile(source, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return "", err
	}
	size, copyErr := io.Copy(out, body)
	closeErr := out.Close()
	if err := errors.Join(copyErr, closeErr); err != nil {
		return "", err
	}
	info, err := os.Stat(source)
	if err != nil {
		return "", err
	}
	fp, err := Fingerprint(source)
	if err != nil {
		return "", err
	}

	lock := s.locks[root.ID]
	lock.Lock()
	defer lock.Unlock()
	duplicate, err := s.Store.HasPresentFingerprint(ctx, fp)
	if err != nil {
		return "", err
	}
	if duplicate {
		return "", ErrUploadDuplicate
	}
	j := job{rel: name, abs: source, size: size, mtime: info.ModTime().UnixNano(), format: format}
	books, err := extractBook(ctx, j)
	if err != nil {
		return "", fmt.Errorf("%w: %w", ErrUploadFormat, err)
	}
	if len(books) == 0 || books[0].book.PageCount == 0 {
		return "", ErrUploadFormat
	}

	dest := filepath.Join(root.Path, name)
	// Link publishes the finished file atomically and fails if a filename is taken.
	if err := os.Link(source, dest); err != nil {
		if errors.Is(err, fs.ErrExist) {
			return "", ErrUploadConflict
		}
		return "", err
	}
	ids, err := s.indexAll(ctx, root, j, fp, books)
	if err != nil {
		return "", errors.Join(err, os.Remove(dest))
	}
	return ids[0], nil // an archive of several issues opens at its first
}
