package library

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/store"
)

// Uploads in parts (backlog B11.1): a file is sent as parts, one after another, each
// starting where the last one ended. What has arrived is on disk, so an upload goes
// on after a dropped connection, a page reload or a server restart. Once the file is
// whole it is checked and published like one sent in a single request.

const (
	// MaxPartBytes is the most one part may hold. It is under Cloudflare's 100 MB.
	MaxPartBytes = 32 << 20
	// PartBytes is the size clients are told to send.
	PartBytes = 8 << 20
	// MaxUploadBytes is the largest file that can be sent in parts.
	MaxUploadBytes = 8 << 30

	partsDir      = ".uploads" // in the uploads folder, where scans don't look
	partsMeta     = "upload.json"
	partsData     = "data"
	partsKept     = 7 * 24 * time.Hour // how long an upload nobody continues is kept
	maxUnfinished = 1000               // uploads one person can have open
)

var (
	ErrNoUpload      = errors.New("this upload is no longer on the server; start it again")
	ErrUploadSize    = errors.New("files must be 8 GiB or smaller")
	ErrUploadPartial = errors.New("part of the file hasn't arrived yet")
	ErrTooManyParts  = errors.New("too many uploads are unfinished; finish or cancel some")
	uploadID         = regexp.MustCompile(`^[0-9a-f]{32}$`)
)

// OffsetError means a part doesn't start where the file on the server ends.
type OffsetError struct{ Received int64 }

func (e *OffsetError) Error() string { return "the part doesn't start where the last one ended" }

// Upload is a file being sent in parts.
type Upload struct {
	ID       string `json:"id"`
	Filename string `json:"filename"`
	Size     int64  `json:"size"`
	// Received is how many of its bytes have arrived.
	Received int64 `json:"received"`
	// Key tells the sender's files apart, so the same file goes on where it stopped.
	Key string `json:"key,omitempty"`
	// Replaces is the uploaded book this file takes the place of.
	Replaces string `json:"replaces,omitempty"`
	// Book is the book it became, once it is in the library.
	Book string `json:"book,omitempty"`

	UserID  int64 `json:"-"`
	Updated int64 `json:"-"`
}

type savedUpload struct {
	Upload
	UserID  int64 `json:"userId"`
	Updated int64 `json:"updated"`
}

// partsState guards the uploads in progress.
type partsState struct {
	mu   sync.Mutex
	busy map[string]*partWriter
}

type partWriter struct {
	mu   sync.Mutex // held while the upload's files are used
	stop func()     // ends the part being written, for a sender that has come back
	uses int
}

// hold locks one upload. A sender whose connection dropped may come back before the
// server notices, so stop ends the part it was sending.
func (s *Scanner) hold(id string, interrupt bool) (*partWriter, func()) {
	s.parts.mu.Lock()
	if s.parts.busy == nil {
		s.parts.busy = map[string]*partWriter{}
	}
	w := s.parts.busy[id]
	if w == nil {
		w = &partWriter{}
		s.parts.busy[id] = w
	}
	w.uses++
	if interrupt && w.stop != nil {
		w.stop()
	}
	s.parts.mu.Unlock()
	w.mu.Lock()
	return w, func() {
		w.mu.Unlock()
		s.parts.mu.Lock()
		if w.uses--; w.uses == 0 {
			delete(s.parts.busy, id)
		}
		s.parts.mu.Unlock()
	}
}

func (s *Scanner) stopWith(w *partWriter, stop func()) {
	s.parts.mu.Lock()
	w.stop = stop
	s.parts.mu.Unlock()
}

func (s *Scanner) partsFolder(id string) (Root, string, error) {
	if id != "" && !uploadID.MatchString(id) {
		return Root{}, "", ErrNoUpload
	}
	if s.IsDatabaseUpload(id) {
		return Root{}, filepath.Join(s.DataDir, partsDir, id), nil
	}
	root, ok := s.UploadRoot()
	if !ok {
		return root, "", ErrUploadsDisabled
	}
	return root, filepath.Join(root.Path, partsDir, id), nil
}

// A copy of Kavita's database (B11.7) is sent like a book, but holds everyone's email and
// password digests. It is kept in the data folder, where only the server reads, and for a
// day at most.

const databaseKept = 24 * time.Hour

// IsDatabaseUpload reports whether an upload is a database.
func (s *Scanner) IsDatabaseUpload(id string) bool {
	if !uploadID.MatchString(id) {
		return false
	}
	st, err := os.Stat(filepath.Join(s.DataDir, partsDir, id))
	return err == nil && st.IsDir()
}

// StartDatabaseUpload begins sending a database.
func (s *Scanner) StartDatabaseUpload(u Upload) (Upload, error) {
	if u.Size <= 0 || u.Size > MaxUploadBytes {
		return u, ErrUploadSize
	}
	s.sweepDatabases()
	raw := make([]byte, 16)
	_, _ = rand.Read(raw)
	u.ID, u.Received, u.Book, u.Replaces = hex.EncodeToString(raw), 0, "", ""
	dir := filepath.Join(s.DataDir, partsDir, u.ID)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return u, err
	}
	err := os.WriteFile(filepath.Join(dir, partsData), nil, 0o600)
	if err == nil {
		err = writeUpload(dir, u)
	}
	if err != nil {
		_ = os.RemoveAll(dir)
	}
	return u, err
}

// DatabaseUpload returns the file of a database that has all arrived. release lets go of
// it, and may be called twice.
func (s *Scanner) DatabaseUpload(userID int64, id string) (file string, release func(), err error) {
	if !s.IsDatabaseUpload(id) {
		return "", nil, ErrNoUpload
	}
	_, unlock := s.hold(id, false)
	release = sync.OnceFunc(unlock)
	u, err := s.Upload(userID, id)
	if err == nil && u.Received != u.Size {
		err = ErrUploadPartial
	}
	if err != nil {
		release()
		return "", nil, err
	}
	return filepath.Join(s.DataDir, partsDir, id, partsData), release, nil
}

// sweepDatabases removes databases nobody finished with.
func (s *Scanner) sweepDatabases() {
	dir := filepath.Join(s.DataDir, partsDir)
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		at := filepath.Join(dir, e.Name())
		st, err := os.Stat(filepath.Join(at, partsData))
		if uploadID.MatchString(e.Name()) && (err != nil || time.Since(st.ModTime()) > databaseKept) {
			_ = os.RemoveAll(at)
		}
	}
}

func readUpload(dir string) (Upload, error) {
	var saved savedUpload
	data, err := os.ReadFile(filepath.Join(dir, partsMeta))
	if errors.Is(err, fs.ErrNotExist) {
		return Upload{}, ErrNoUpload
	} else if err != nil {
		return Upload{}, err
	}
	if err := json.Unmarshal(data, &saved); err != nil {
		return Upload{}, err
	}
	u := saved.Upload
	u.UserID, u.Updated = saved.UserID, saved.Updated
	if u.Book != "" {
		u.Received = u.Size
		return u, nil
	}
	st, err := os.Stat(filepath.Join(dir, partsData))
	if errors.Is(err, fs.ErrNotExist) {
		return Upload{}, ErrNoUpload
	} else if err != nil {
		return Upload{}, err
	}
	u.Received = st.Size()
	u.Updated = max(u.Updated, st.ModTime().Unix())
	return u, nil
}

func writeUpload(dir string, u Upload) error {
	u.Updated = time.Now().Unix()
	data, err := json.Marshal(savedUpload{Upload: u, UserID: u.UserID, Updated: u.Updated})
	if err != nil {
		return err
	}
	tmp := filepath.Join(dir, partsMeta+".tmp")
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(dir, partsMeta))
}

// Uploads lists one person's unfinished uploads, the oldest first, and forgets those
// nobody has continued for a week.
func (s *Scanner) Uploads(userID int64) ([]Upload, error) {
	_, dir, err := s.partsFolder("")
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	out := []Upload{}
	old := time.Now().Add(-partsKept).Unix()
	for _, e := range entries {
		if !uploadID.MatchString(e.Name()) {
			continue
		}
		at := filepath.Join(dir, e.Name())
		u, err := readUpload(at)
		if err != nil || u.Updated < old {
			if info, ierr := e.Info(); ierr == nil && info.ModTime().Unix() < old {
				_ = os.RemoveAll(at)
			}
			continue
		}
		if u.UserID == userID && u.Book == "" {
			out = append(out, u)
		}
	}
	slices.SortFunc(out, func(a, b Upload) int { return int(a.Updated - b.Updated) })
	return out, nil
}

// StartUpload begins an upload, or returns the unfinished one with the same key, name
// and size.
func (s *Scanner) StartUpload(u Upload) (Upload, error) {
	if !validName(u.Filename) {
		return u, ErrUploadName
	}
	if u.Size <= 0 || u.Size > MaxUploadBytes {
		return u, ErrUploadSize
	}
	s.partsStart.Lock()
	defer s.partsStart.Unlock()
	open, err := s.Uploads(u.UserID)
	if err != nil {
		return u, err
	}
	for _, o := range open {
		if u.Key != "" && o.Key == u.Key && o.Filename == u.Filename && o.Size == u.Size && o.Replaces == u.Replaces {
			return o, nil
		}
	}
	if len(open) >= maxUnfinished {
		return u, ErrTooManyParts
	}
	raw := make([]byte, 16)
	_, _ = rand.Read(raw)
	u.ID, u.Received, u.Book = hex.EncodeToString(raw), 0, ""
	_, dir, err := s.partsFolder(u.ID)
	if err != nil {
		return u, err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return u, err
	}
	err = os.WriteFile(filepath.Join(dir, partsData), nil, 0o644)
	if err == nil {
		err = writeUpload(dir, u)
	}
	if err != nil {
		_ = os.RemoveAll(dir)
	}
	return u, err
}

// UploadState is how much of an upload has arrived. The sender asks it before going
// on, so a part still being written for its dropped connection ends first.
func (s *Scanner) UploadState(userID int64, id string) (Upload, error) {
	if u, err := s.Upload(userID, id); err != nil {
		return u, err
	}
	_, release := s.hold(id, true)
	defer release()
	return s.Upload(userID, id)
}

// Upload returns one person's upload.
func (s *Scanner) Upload(userID int64, id string) (Upload, error) {
	_, dir, err := s.partsFolder(id)
	if err != nil {
		return Upload{}, err
	}
	u, err := readUpload(dir)
	if err == nil && u.UserID != userID {
		return Upload{}, ErrNoUpload
	}
	return u, err
}

// WritePart adds a part that starts at offset. It keeps whatever arrived when the
// connection drops. stop must make reading body fail; it is called when the same
// upload is used again meanwhile.
func (s *Scanner) WritePart(userID int64, id string, offset int64, body io.Reader, stop func()) (Upload, error) {
	_, dir, err := s.partsFolder(id)
	if err != nil {
		return Upload{}, err
	}
	w, release := s.hold(id, true)
	defer release()
	u, err := s.Upload(userID, id)
	if err != nil {
		return u, err
	}
	if u.Book != "" || offset != u.Received {
		return u, &OffsetError{Received: u.Received}
	}
	s.stopWith(w, stop)
	defer s.stopWith(w, nil)
	f, err := os.OpenFile(filepath.Join(dir, partsData), os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return u, err
	}
	n, err := io.Copy(f, io.LimitReader(body, u.Size-u.Received))
	u.Received += n
	if err == nil {
		// Anything after the file's end means it isn't the file that was announced.
		if extra, _ := io.CopyN(io.Discard, body, 1); extra > 0 {
			err = ErrUploadSize
		}
	}
	return u, errors.Join(err, f.Sync(), f.Close())
}

// CancelUpload removes an unfinished upload.
func (s *Scanner) CancelUpload(userID int64, id string) error {
	_, dir, err := s.partsFolder(id)
	if err != nil {
		return err
	}
	_, release := s.hold(id, true)
	defer release()
	if _, err := s.Upload(userID, id); err != nil {
		return err
	}
	return os.RemoveAll(dir)
}

// FinishUpload publishes a whole file and returns its book. Asked again, it answers
// the same, since the first answer may not have arrived. A file that can't be added
// is removed.
func (s *Scanner) FinishUpload(ctx context.Context, userID int64, id string) (string, error) {
	root, dir, err := s.partsFolder(id)
	if err != nil {
		return "", err
	}
	_, release := s.hold(id, false)
	defer release()
	u, err := s.Upload(userID, id)
	if err != nil || u.Book != "" {
		return u.Book, err
	}
	if u.Received != u.Size {
		return "", ErrUploadPartial
	}
	if s.IsDatabaseUpload(id) {
		return "", ErrUploadFormat
	}
	// The parser goes by the file's name.
	data, stage := filepath.Join(dir, partsData), filepath.Join(dir, "book")
	if err := os.MkdirAll(stage, 0o755); err != nil {
		return "", err
	}
	source := filepath.Join(stage, u.Filename)
	_ = os.Remove(source)
	if err := os.Link(data, source); err != nil {
		return "", err
	}
	j, fp, err := stagedJob(root, u.Filename, source)
	if err != nil {
		return "", err
	}
	if u.Replaces != "" {
		var b *store.Book
		if b, err = s.Store.Book(ctx, u.Replaces); err == nil {
			u.Book, err = b.ID, s.replace(ctx, b, u.Filename, source, j, fp)
		}
	} else {
		u.Book, err = s.publish(ctx, root, u.Filename, source, j, fp)
	}
	if err != nil {
		if UploadRefused(err) {
			_ = os.RemoveAll(dir)
		}
		return "", err
	}
	_ = os.RemoveAll(stage)
	if err := writeUpload(dir, u); err != nil {
		return "", err
	}
	return u.Book, os.Remove(data)
}

// UploadRefused reports whether trying the same file again would fail the same way.
func UploadRefused(err error) bool {
	for _, e := range []error{ErrUploadFormat, ErrUploadDuplicate, ErrUploadConflict, ErrNotUploaded, ErrSharedFile, store.ErrNotFound} {
		if errors.Is(err, e) {
			return true
		}
	}
	return false
}

// validName reports whether a file of this name can be uploaded.
func validName(name string) bool {
	return formatOf(name) != "" && fs.ValidPath(name) && !strings.HasPrefix(name, ".") &&
		!strings.ContainsAny(name, "/\\") && !hasControl(name) && len(name) <= 255
}
