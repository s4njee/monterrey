package library

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"unicode"
)

var (
	ErrUploadsDisabled = errors.New("uploads are disabled")
	ErrUploadName      = errors.New("choose an EPUB, PDF, comic, Kindle, FB2 or text file with a valid filename")
	ErrUploadFormat    = errors.New("the file could not be opened as a book")
	ErrUploadDuplicate = errors.New("this book already exists in the library")
	ErrUploadConflict  = errors.New("a different file has this name in Uploads; rename it and try again")
)

// UploadError is why a file couldn't be read as a book, in words for the person who
// sent it.
type UploadError struct {
	Reason string
	Err    error
}

func (e *UploadError) Error() string   { return e.Reason }
func (e *UploadError) Unwrap() []error { return []error{ErrUploadFormat, e.Err} }

// DuplicateError is ErrUploadDuplicate with the book the file already is, so a client can
// go to it, or carry notes made elsewhere over to it (backlog B11.3).
type DuplicateError struct{ Book string }

func (e *DuplicateError) Error() string { return ErrUploadDuplicate.Error() }
func (e *DuplicateError) Unwrap() error { return ErrUploadDuplicate }

func hasControl(name string) bool { return strings.IndexFunc(name, unicode.IsControl) >= 0 }

// stage writes a complete file into a folder scans don't see, ready to be read. The
// caller removes the folder.
func (s *Scanner) stage(root Root, name string, body io.Reader) (stage, source string, j job, fp string, err error) {
	if !validName(name) {
		return "", "", j, "", ErrUploadName
	}
	if stage, err = os.MkdirTemp(root.Path, ".upload-"); err != nil {
		return "", "", j, "", err
	}
	defer func() {
		if err != nil {
			_ = os.RemoveAll(stage)
		}
	}()
	source = filepath.Join(stage, name)
	out, err := os.OpenFile(source, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return stage, source, j, "", err
	}
	_, copyErr := io.Copy(out, body)
	if err = errors.Join(copyErr, out.Close()); err != nil {
		return stage, source, j, "", err
	}
	j, fp, err = stagedJob(root, name, source)
	return stage, source, j, fp, err
}

// stagedJob describes a staged file as a scan would.
func stagedJob(root Root, name, source string) (job, string, error) {
	info, err := os.Stat(source)
	if err != nil {
		return job{}, "", err
	}
	fp, err := Fingerprint(source)
	return job{rel: name, abs: source, size: info.Size(), mtime: info.ModTime().UnixNano(), format: formatOf(name), kind: root.Kind}, fp, err
}

// Import stages a complete file, then publishes and indexes it under the same
// lock as a scan. The staging folder stays invisible to the scanner.
func (s *Scanner) Import(ctx context.Context, name string, body io.Reader) (string, error) {
	root, ok := s.UploadRoot()
	if !ok {
		return "", ErrUploadsDisabled
	}
	stage, source, j, fp, err := s.stage(root, name, body)
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(stage)
	return s.publish(ctx, root, name, source, j, fp)
}

// publish checks a staged file, moves it into Uploads and indexes it.
func (s *Scanner) publish(ctx context.Context, root Root, name, source string, j job, fp string) (string, error) {
	lock := s.locks[root.ID]
	lock.Lock()
	defer lock.Unlock()
	there, err := s.Store.PresentWithFingerprint(ctx, fp)
	if err != nil {
		return "", err
	}
	if there != "" {
		return "", &DuplicateError{Book: there}
	}
	books, err := s.extract(ctx, j, fp)
	if err != nil {
		return "", &UploadError{Reason: scanReason(j.format, err), Err: err}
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
	latest, err := s.Store.LatestAdded(ctx)
	if err != nil {
		return "", errors.Join(err, os.Remove(dest))
	}
	ids, err := s.indexAll(ctx, root, j, fp, books)
	if err != nil {
		return "", errors.Join(err, os.Remove(dest))
	}
	s.tellAdded(ctx, root.ID, latest)
	return ids[0], nil // an archive of several issues opens at its first
}
