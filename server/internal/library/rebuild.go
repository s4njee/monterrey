package library

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sync"

	"monterrey/server/internal/store"
)

// RebuildCovers makes every book's cover again from its file, except those an admin chose.
// A file that can't be read keeps the covers it has: the next scan reports it. Books whose
// file changed since the last scan are left to the next one.
func (s *Scanner) RebuildCovers(ctx context.Context, report func(done, total int)) error {
	books, err := s.Store.CoverBooks(ctx)
	if err != nil {
		return err
	}
	var files [][]store.CoverBook // the books in each file
	for i, b := range books {
		if i > 0 && books[i-1].LibraryID == b.LibraryID && books[i-1].RelPath == b.RelPath {
			files[len(files)-1] = append(files[len(files)-1], b)
		} else {
			files = append(files, []store.CoverBook{b})
		}
	}
	report(0, len(files))

	ch := make(chan []store.CoverBook)
	var mu sync.Mutex
	var wg sync.WaitGroup
	done, failed := 0, 0
	for range max(1, min(runtime.NumCPU()/2, 4)) { // people are reading meanwhile
		wg.Go(func() {
			for file := range ch {
				err := s.rebuildCovers(ctx, file)
				if err != nil {
					s.Log.Warn("cover not made again", "path", file[0].RelPath, "err", err)
				}
				mu.Lock()
				if err != nil {
					failed++
				}
				done++
				report(done, len(files))
				mu.Unlock()
			}
		})
	}
	for _, file := range files {
		if ctx.Err() != nil {
			break
		}
		ch <- file
	}
	close(ch)
	wg.Wait()
	if err := ctx.Err(); err != nil {
		return err
	}
	if failed > 0 {
		return fmt.Errorf("%d of %d files couldn't be read; their books keep the covers they had", failed, len(files))
	}
	return nil
}

func (s *Scanner) rebuildCovers(ctx context.Context, file []store.CoverBook) error {
	first := file[0]
	root, ok := s.Root(first.LibraryID)
	if !ok {
		return nil
	}
	abs := filepath.Join(root.Path, filepath.FromSlash(first.RelPath))
	size, mtime := first.Size, first.MTime
	fi, err := os.Stat(abs)
	if err != nil {
		return err
	}
	if !fi.IsDir() && (fi.Size() != size || fi.ModTime().UnixNano() != mtime) {
		return nil
	}
	format := formatOf(abs)
	if fi.IsDir() {
		format = "images"
	}
	found, err := s.extract(ctx, job{rel: first.RelPath, abs: abs, size: size, mtime: mtime, format: format, kind: root.Kind}, first.Fingerprint)
	if err != nil {
		return err
	}
	for _, b := range file {
		for _, ex := range found {
			if ex.book.Part != b.Part {
				continue
			}
			// An admin may have chosen a cover since the list was made.
			edited, err := s.Store.EditedFields(ctx, []string{b.ID})
			if err != nil {
				return err
			}
			if slices.Contains(edited[b.ID], "cover") {
				continue
			}
			before, _ := os.ReadFile(CoverPath(s.DataDir, b.ID, "md"))
			has := len(ex.cover) > 0
			if has {
				if err := writeCovers(s.DataDir, b.ID, ex.cover); err != nil {
					return err
				}
			} else {
				removeCovers(s.DataDir, b.ID)
			}
			after, _ := os.ReadFile(CoverPath(s.DataDir, b.ID, "md"))
			if has != b.HasCover || !bytes.Equal(before, after) {
				if err := s.Store.CoverChanged(ctx, b.ID, has); err != nil {
					return err
				}
			}
		}
	}
	return nil
}
