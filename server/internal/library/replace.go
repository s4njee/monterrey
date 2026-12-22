package library

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

// ErrNotUploaded means a book isn't in Uploads, so the server doesn't change its file.
var ErrNotUploaded = errors.New("only an uploaded book's file can be changed here")

// ErrSharedFile means a book is one issue of an archive that holds several.
var ErrSharedFile = errors.New("this issue shares its file with others")

// uploaded finds an uploaded book's file.
func (s *Scanner) uploaded(b *store.Book) (Root, string, error) {
	root, ok := s.UploadRoot()
	if !ok || b.LibraryID != root.ID {
		return Root{}, "", ErrNotUploaded
	}
	if b.Part != "" {
		return Root{}, "", ErrSharedFile
	}
	return root, filepath.Join(root.Path, filepath.FromSlash(b.RelPath)), nil
}

// Remove deletes an uploaded book: its file, covers, and everyone's place and notes in it.
func (s *Scanner) RemoveUploaded(ctx context.Context, b *store.Book) error {
	root, file, err := s.uploaded(b)
	if err != nil {
		return err
	}
	lock := s.locks[root.ID]
	lock.Lock()
	defer lock.Unlock()
	if err := os.Remove(file); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	removeCovers(s.DataDir, b.ID)
	return s.Store.DeleteBook(ctx, b.ID)
}

// Replace puts another file in an uploaded book's place, keeping its id, so everyone's
// place and notes stay. The old file goes only once the new one is indexed.
func (s *Scanner) Replace(ctx context.Context, b *store.Book, name string, body io.Reader) error {
	root, _, err := s.uploaded(b)
	if err != nil {
		return err
	}
	stage, source, j, fp, err := s.stage(root, name, body)
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	return s.replace(ctx, b, name, source, j, fp)
}

func (s *Scanner) replace(ctx context.Context, b *store.Book, name, source string, j job, fp string) error {
	root, old, err := s.uploaded(b)
	if err != nil {
		return err
	}
	if readAs(j.format) != b.Format && !(comicFormats[j.format] && comicFormats[b.Format]) {
		return fmt.Errorf("%w: places and notes only carry over to a file of the same kind", ErrUploadFormat)
	}

	lock := s.locks[root.ID]
	lock.Lock()
	defer lock.Unlock()
	if fp != b.Fingerprint {
		if there, err := s.Store.PresentWithFingerprint(ctx, fp); err != nil {
			return err
		} else if there != "" {
			return &DuplicateError{Book: there}
		}
	}
	books, err := s.extract(ctx, j, fp)
	if err != nil {
		return &UploadError{Reason: scanReason(j.format, err), Err: err}
	}
	if len(books) != 1 || books[0].book.PageCount == 0 {
		return ErrUploadFormat
	}
	dest := filepath.Join(root.Path, name)
	if dest == old {
		// Keep the old file until the new one is in: a rename replaces it at once.
		if err := os.Rename(source, dest); err != nil {
			return err
		}
	} else {
		if err := os.Link(source, dest); err != nil {
			if errors.Is(err, os.ErrExist) {
				return ErrUploadConflict
			}
			return err
		}
	}
	if err := s.Store.MoveBook(ctx, b.ID, name); err != nil {
		return err
	}
	if _, err := s.indexAll(ctx, root, j, fp, books); err != nil {
		return err
	}
	if dest != old {
		if err := os.Remove(old); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

// ErrNoCover means what was chosen can't be a cover.
var ErrNoCover = errors.New("that isn't a picture this server can read")

// SetCover makes a picture a book's cover, and keeps scans from changing it.
func (s *Scanner) SetCover(ctx context.Context, b *store.Book, picture []byte, from any) error {
	if err := writeCovers(s.DataDir, b.ID, picture); err != nil {
		return fmt.Errorf("%w: %w", ErrNoCover, err)
	}
	return s.Store.LockCover(ctx, b.ID, from)
}

// SetCoverPage makes one of a comic's pages its cover. n counts from 1.
func (s *Scanner) SetCoverPage(ctx context.Context, b *store.Book, file string, n int) error {
	if !comicFormats[b.Format] || n < 1 || n > len(b.Pages) {
		return ErrNoCover
	}
	a, err := comics.Open(file)
	if err != nil {
		return err
	}
	defer a.Close()
	at := pageIndex(a, b.Pages[n-1].Name)
	if at < 0 {
		return ErrNoCover
	}
	rc, _, err := a.OpenPage(at)
	if err != nil {
		return err
	}
	defer rc.Close()
	data, err := io.ReadAll(io.LimitReader(rc, 64<<20))
	if err != nil {
		return err
	}
	return s.SetCover(ctx, b, data, map[string]int{"page": n})
}

// ResetCover gives a book the cover its file has.
func (s *Scanner) ResetCover(ctx context.Context, b *store.Book, file string) error {
	root, ok := s.Root(b.LibraryID)
	if !ok {
		return store.ErrNotFound
	}
	books, err := extractBook(ctx, job{rel: b.RelPath, abs: file, size: b.Size, format: b.Format, kind: root.Kind})
	if err != nil {
		return err
	}
	if len(books) == 1 {
		addCalibre(books[0], filepath.Join(root.Path, filepath.FromSlash(b.RelPath)))
	}
	for _, ex := range books {
		if ex.book.Part != b.Part {
			continue
		}
		has := len(ex.cover) > 0 && writeCovers(s.DataDir, b.ID, ex.cover) == nil
		if !has {
			removeCovers(s.DataDir, b.ID)
		}
		return s.Store.UnlockCover(ctx, b.ID, has)
	}
	return store.ErrNotFound
}
