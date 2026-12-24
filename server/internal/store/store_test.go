package store

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"
)

func newStore(t *testing.T) *Store {
	t.Helper()
	s, err := Open(context.Background(), ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func TestMigrationsAndDowngradeRefusal(t *testing.T) {
	ctx := context.Background()
	file := filepath.Join(t.TempDir(), "m.db")
	s, err := Open(ctx, file)
	if err != nil {
		t.Fatal(err)
	}
	v, _ := s.SchemaVersion(ctx)
	if v < 1 {
		t.Fatalf("schema version %d", v)
	}
	// Pretend a newer server wrote this database.
	if _, err := s.DB.Exec(`INSERT INTO schema_migrations (version, applied_at) VALUES (999, 0)`); err != nil {
		t.Fatal(err)
	}
	s.Close()
	if _, err := Open(ctx, file); !errors.Is(err, ErrDowngrade) {
		t.Fatalf("expected ErrDowngrade, got %v", err)
	}
}

// TestBooksRebuildKeepsReadingState runs 0005 (which rebuilds books with foreign
// keys off) over a database with reading state, and checks nothing cascades away.
func TestBooksRebuildKeepsReadingState(t *testing.T) {
	ctx := context.Background()
	file := filepath.Join(t.TempDir(), "m.db")
	s, err := Open(ctx, file)
	if err != nil {
		t.Fatal(err)
	}
	libs, _ := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}})
	id, err := s.SaveBook(ctx, book(libs["Books"], "a.epub", "Middlemarch", "fp1"))
	if err != nil {
		t.Fatal(err)
	}
	u, err := s.CreateUser(ctx, "reader", "hash", false)
	if err != nil {
		t.Fatal(err)
	}
	device, err := s.CreateToken(ctx, u.ID, "device", "test-digest", "Reader", "ios", nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		`INSERT INTO user_books (user_id, book_id, status, total_progression) VALUES (?, ?, 'reading', 0.5)`,
		`INSERT INTO sync_items (user_id, book_id, kind, item_id, updated_at, payload) VALUES (?, ?, 'highlight', 'h1', 1, '{}')`,
	} {
		if _, err := s.DB.ExecContext(ctx, q, u.ID, id); err != nil {
			t.Fatal(err)
		}
	}
	// Restore the old token schema too, then apply 0005 and later migrations.
	if _, err := s.DB.ExecContext(ctx, `ALTER TABLE tokens DROP COLUMN scope;
		ALTER TABLE libraries DROP COLUMN source;
		ALTER TABLE libraries DROP COLUMN kind;
		ALTER TABLE libraries DROP COLUMN removed_at;
		ALTER TABLE libraries DROP COLUMN formats;
		ALTER TABLE libraries DROP COLUMN exclude;
		ALTER TABLE libraries DROP COLUMN watch;
		ALTER TABLE libraries DROP COLUMN on_home;
		ALTER TABLE libraries DROP COLUMN in_search;
		ALTER TABLE libraries DROP COLUMN scan_interval;
		ALTER TABLE libraries DROP COLUMN cover_at;
		DROP TABLE book_passages;
		DROP TABLE book_text_fts;
		DROP TABLE fonts;
		DROP TABLE recognitions;
		DROP TABLE recognised_pages;
		DROP TABLE manga_follows;
		DROP TABLE series_keys;
		DROP TABLE book_edits;
		DROP TABLE book_terms;
		DROP TABLE duplicate_choices;
		DROP TABLE user_items;
		DROP TABLE tracked_series;
		DROP TABLE trackers;
		DROP TABLE kindles;
		DROP TABLE koreader_keys;
		DROP TABLE koreader_places;
		DROP TABLE reading_sessions;
		DROP TABLE reading_list_entries;
		DROP TABLE reading_lists;
		DROP TABLE series_seen;
		DROP TABLE catalogs;
		DROP TABLE invites;
		DROP TABLE private_books;
		DROP TABLE private_libraries;
		ALTER TABLE users DROP COLUMN private_pin;
		DROP TABLE recovery_codes;
		DROP TABLE identities;
		ALTER TABLE users DROP COLUMN totp_secret;
		ALTER TABLE users DROP COLUMN totp_step;
		ALTER TABLE users DROP COLUMN can_download;
		ALTER TABLE users DROP COLUMN can_upload;
		ALTER TABLE users DROP COLUMN can_edit;
		ALTER TABLE users DROP COLUMN max_age;
		ALTER TABLE users DROP COLUMN hide_unrated;
		DROP TABLE task_runs;
		DROP TABLE server_settings;
		DROP TABLE series;
		ALTER TABLE users DROP COLUMN manga_country;
		DELETE FROM schema_migrations WHERE version >= 5`); err != nil {
		t.Fatal(err)
	}
	s.Close()
	if s, err = Open(ctx, file); err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	_, saved, err := s.Authenticate(ctx, "test-digest")
	if err != nil || saved.ID != device.ID || saved.Scope != "" {
		t.Fatalf("device token changed during migration: %v", err)
	}
	var n int
	for table, want := range map[string]int{"user_books": 1, "sync_items": 1, "books": 1} {
		_ = s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM `+table).Scan(&n)
		if n != want {
			t.Errorf("%s has %d rows after the rebuild, want %d", table, n, want)
		}
	}
	var fk int
	_ = s.DB.QueryRowContext(ctx, `PRAGMA foreign_keys`).Scan(&fk)
	if fk != 1 {
		t.Error("foreign keys were left off")
	}
	pdf := book(libs["Books"], "b.pdf", "A Field Guide", "fp2")
	pdf.Format = "pdf"
	if _, err := s.SaveBook(ctx, pdf); err != nil {
		t.Fatalf("saving a PDF: %v", err)
	}
	// Deleting a book still cascades.
	if _, err := s.DB.ExecContext(ctx, `DELETE FROM books WHERE id = ?`, id); err != nil {
		t.Fatal(err)
	}
	_ = s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM user_books`).Scan(&n)
	if n != 0 {
		t.Error("foreign keys don't cascade after the rebuild")
	}
}

func book(lib int64, path, title, fp string) *Book {
	return &Book{LibraryID: lib, RelPath: path, Format: "epub", Size: 10, MTime: 1, Fingerprint: fp,
		Title: title, SortTitle: title, Authors: []Author{{Name: "George Eliot", Sort: "Eliot, George"}}, SortAuthor: "Eliot, George",
		ReadingDirection: "ltr"}
}

func TestBooksLifecycle(t *testing.T) {
	ctx := context.Background()
	s := newStore(t)
	now := time.Unix(1_800_000_000, 0)
	s.SetClock(func() time.Time { return now })

	libs, err := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}, {Name: "Comics", Root: "/comics"}})
	if err != nil {
		t.Fatal(err)
	}
	books, comics := libs["Books"], libs["Comics"]

	id1, err := s.SaveBook(ctx, book(books, "a/middlemarch.epub", "Middlemarch", "fp1"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.SaveBook(ctx, book(books, "persuasion.epub", "Persuasion", "fp2")); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SaveBook(ctx, book(comics, "issue1.cbz", "Issue One", "fp3")); err != nil {
		t.Fatal(err)
	}

	// Re-saving the same path keeps the id.
	again, _ := s.SaveBook(ctx, book(books, "a/middlemarch.epub", "Middlemarch", "fp1"))
	if again != id1 {
		t.Fatalf("id changed on update: %s -> %s", id1, again)
	}

	// A user, their state, and search.
	u, err := s.CreateFirstAdmin(ctx, "ada", "hash")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.CreateFirstAdmin(ctx, "bob", "hash"); !errors.Is(err, ErrConflict) {
		t.Fatalf("second first-admin: %v", err)
	}
	reading := "reading"
	if err := s.SetUserBook(ctx, u.ID, id1, &reading, true, true); err != nil {
		t.Fatal(err)
	}
	res, err := s.ListBooks(ctx, ListOptions{UserID: u.ID, Status: "reading"})
	if err != nil || res.Total != 1 || res.Books[0].ID != id1 || res.Books[0].State.Status != "reading" {
		t.Fatalf("status filter: %+v %v", res, err)
	}
	res, _ = s.ListBooks(ctx, ListOptions{UserID: u.ID, Query: "midd"})
	if res.Total != 1 || res.Books[0].Title != "Middlemarch" {
		t.Fatalf("search prefix: %+v", res)
	}
	res, _ = s.ListBooks(ctx, ListOptions{UserID: u.ID, Query: "eliot"})
	if res.Total != 3 {
		t.Fatalf("author search: total %d", res.Total)
	}
	cr, _ := s.ContinueReading(ctx, u.ID)
	if cr == nil || cr.ID != id1 {
		t.Fatalf("continue reading: %+v", cr)
	}

	// Pagination.
	page1, _ := s.ListBooks(ctx, ListOptions{UserID: u.ID, Sort: "title", Limit: 2})
	page2, _ := s.ListBooks(ctx, ListOptions{UserID: u.ID, Sort: "title", Limit: 2, Cursor: page1.NextCursor})
	if len(page1.Books) != 2 || page1.NextCursor == "" || len(page2.Books) != 1 || page2.NextCursor != "" {
		t.Fatalf("pagination: %d/%q then %d/%q", len(page1.Books), page1.NextCursor, len(page2.Books), page2.NextCursor)
	}

	// Library restriction.
	if err := s.UpdateUser(ctx, u.ID, true, false, Access{LibraryIDs: []int64{comics}}); err != nil {
		t.Fatal(err)
	}
	res, _ = s.ListBooks(ctx, ListOptions{UserID: u.ID})
	if res.Total != 1 || res.Books[0].Title != "Issue One" {
		t.Fatalf("restricted list: %+v", res)
	}
	if _, err := s.BookForUser(ctx, u.ID, id1); !errors.Is(err, ErrNotFound) {
		t.Fatalf("restricted book should be hidden: %v", err)
	}
	_ = s.UpdateUser(ctx, u.ID, true, false, Access{})

	// Move: file disappears, reappears elsewhere with the same fingerprint -> same id.
	if err := s.MarkMissing(ctx, []string{id1}); err != nil {
		t.Fatal(err)
	}
	if b, _ := s.BookForUser(ctx, u.ID, id1); b != nil {
		t.Fatal("missing book should not be listed")
	}
	moved, _ := s.SaveBook(ctx, book(books, "classics/middlemarch.epub", "Middlemarch", "fp1"))
	if moved != id1 {
		t.Fatalf("move lost identity: %s -> %s", id1, moved)
	}
	b, _ := s.BookForUser(ctx, u.ID, id1)
	if b == nil || b.RelPath != "classics/middlemarch.epub" || b.State.Status != "reading" {
		t.Fatalf("moved book: %+v", b)
	}

	// Purge after grace.
	_ = s.MarkMissing(ctx, []string{id1})
	now = now.Add(48 * time.Hour)
	purged, _ := s.PurgeMissing(ctx, now.Add(-24*time.Hour).Unix())
	if len(purged) != 1 || purged[0] != id1 {
		t.Fatalf("purged %v", purged)
	}
	if _, err := s.Book(ctx, id1); !errors.Is(err, ErrNotFound) {
		t.Fatal("purged book still present")
	}
}

func TestTokens(t *testing.T) {
	ctx := context.Background()
	s := newStore(t)
	u, _ := s.CreateUser(ctx, "ada", "h", false)
	if _, err := s.CreateUser(ctx, "ADA", "h", false); !errors.Is(err, ErrConflict) {
		t.Fatalf("usernames should be case-insensitive unique: %v", err)
	}
	tok, _ := s.CreateToken(ctx, u.ID, "device", "hash1", "Pixel", "android", nil)
	if got, _, err := s.Authenticate(ctx, "hash1"); err != nil || got.ID != u.ID {
		t.Fatalf("authenticate: %v", err)
	}
	if err := s.RevokeToken(ctx, u.ID, tok.ID); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.Authenticate(ctx, "hash1"); !errors.Is(err, ErrNotFound) {
		t.Fatal("revoked token still works")
	}
	_, _ = s.CreateToken(ctx, u.ID, "device", "hash2", "Pixel", "android", nil)
	_ = s.UpdateUser(ctx, u.ID, false, true, ReaderAccess()) // disable
	if _, _, err := s.Authenticate(ctx, "hash2"); !errors.Is(err, ErrNotFound) {
		t.Fatal("disabled user's token still works")
	}
}

// TestLibrariesDroppedFromConfigStay checks a library taken out of MONTERREY_LIBRARIES
// keeps its books and becomes one managed in Admin (SRV-2).
func TestLibrariesDroppedFromConfigStay(t *testing.T) {
	ctx := context.Background()
	s := newStore(t)
	ids, err := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}, {Name: "Manga", Root: "/manga", Kind: KindManga}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.SaveBook(ctx, book(ids["Manga"], "a.cbz", "Volume 1", "fp1")); err != nil {
		t.Fatal(err)
	}
	if _, err := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}}); err != nil {
		t.Fatal(err)
	}
	web, err := s.WebLibraries(ctx)
	if err != nil || len(web) != 1 || web[0].ID != ids["Manga"] || web[0].Kind != KindManga || web[0].Root != "/manga" {
		t.Fatalf("web libraries %+v, %v", web, err)
	}
	libs, _ := s.Libraries(ctx, 0)
	if len(libs) != 2 || libs[1].Books != 1 || libs[1].Source != SourceWeb || libs[0].Source != SourceEnv {
		t.Fatalf("libraries %+v", libs)
	}
	// Named in configuration again, it's back to being set there.
	if _, err := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Manga", Root: "/manga"}}); err != nil {
		t.Fatal(err)
	}
	if web, _ := s.WebLibraries(ctx); len(web) != 1 || web[0].Name != "Books" {
		t.Fatalf("web libraries after re-adding to config: %+v", web)
	}
}

func TestRebuildSearch(t *testing.T) {
	ctx := context.Background()
	s, err := Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	libs, _ := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}})
	id, err := s.SaveIndexedBook(ctx, book(libs["Books"], "a.epub", "Middlemarch", "fp1"), []Passage{{Href: "one.xhtml", Body: "a tolerable prospect"}})
	if err != nil {
		t.Fatal(err)
	}
	found := func() (titles, passages int) {
		t.Helper()
		if err := s.DB.QueryRowContext(ctx, `SELECT (SELECT COUNT(*) FROM books_fts WHERE books_fts MATCH 'middlemarch' AND book_id = ?),
			(SELECT COUNT(*) FROM book_text_fts WHERE book_text_fts MATCH 'tolerable')`, id).Scan(&titles, &passages); err != nil {
			t.Fatal(err)
		}
		return titles, passages
	}
	if _, err := s.DB.ExecContext(ctx, `DELETE FROM books_fts; INSERT INTO book_text_fts(book_text_fts) VALUES ('delete-all')`); err != nil {
		t.Fatal(err)
	}
	if titles, passages := found(); titles != 0 || passages != 0 {
		t.Fatalf("the index wasn't lost: %d, %d", titles, passages)
	}
	for range 2 { // again changes nothing
		if err := s.RebuildSearch(ctx); err != nil {
			t.Fatal(err)
		}
		if titles, passages := found(); titles != 1 || passages != 1 {
			t.Errorf("found %d titles and %d passages, want 1 of each", titles, passages)
		}
	}
}
