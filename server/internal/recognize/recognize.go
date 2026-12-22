// Package recognize reads the text of scanned PDFs on this machine (backlog
// B6.8), with Tesseract when it's installed. Nothing is sent anywhere, and the
// file is only read: the text goes in the database, where search and the
// readers' text view find it.
package recognize

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/library"
	"monterrey/server/internal/pdfdoc"
	"monterrey/server/internal/store"
)

const (
	// pageWidth gives a printed page about 240 dots per inch, which Tesseract
	// reads well.
	pageWidth = 2000
	// pageTimeout bounds one page; a page that takes longer is left without text.
	pageTimeout = 2 * time.Minute
	// maxPage is the most text kept of a page.
	maxPage = 64 << 10
)

var (
	ErrUnavailable = errors.New("reading text from pages needs Tesseract, which isn't installed on the server")
	ErrLanguage    = errors.New("the server's Tesseract doesn't have this language")
)

// Recognizer works through the books asked for, one page at a time.
type Recognizer struct {
	store   *store.Store
	scanner *library.Scanner
	log     *slog.Logger
	program string // "" when Tesseract isn't there
	wake    chan struct{}

	langs func() []string

	mu     sync.Mutex
	book   string // being read
	cancel context.CancelFunc
}

// New looks for program, or for tesseract in PATH when it's "".
func New(st *store.Store, scanner *library.Scanner, program string, log *slog.Logger) *Recognizer {
	r := &Recognizer{store: st, scanner: scanner, log: log, wake: make(chan struct{}, 1)}
	if program == "" {
		program = "tesseract"
	}
	if found, err := exec.LookPath(program); err == nil {
		r.program = found
	}
	r.langs = sync.OnceValue(r.readLanguages)
	return r
}

// Languages are the ones Tesseract has here, such as "eng"; none when it isn't installed.
func (r *Recognizer) Languages() []string {
	if r == nil || r.program == "" {
		return nil
	}
	return r.langs()
}

func (r *Recognizer) readLanguages() []string {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, r.program, "--list-langs").Output()
	if err != nil {
		r.log.Warn("tesseract can't be used", "program", r.program, "err", err)
		return nil
	}
	var langs []string
	for i, line := range strings.Split(string(out), "\n") {
		line = strings.TrimSpace(line)
		// The first line is a heading; osd only finds a page's orientation.
		if i > 0 && line != "" && line != "osd" {
			langs = append(langs, line)
		}
	}
	return langs
}

// Request queues a book. An empty language is the book's own when Tesseract
// has it, else English, else the first there is.
func (r *Recognizer) Request(ctx context.Context, b *store.Book, language string) error {
	langs := r.Languages() // none for a nil Recognizer
	if len(langs) == 0 {
		return ErrUnavailable
	}
	if language == "" {
		language = pick(langs, b.Language)
	}
	for _, l := range strings.Split(language, "+") {
		if !slices.Contains(langs, l) {
			return ErrLanguage
		}
	}
	if err := r.store.RequestRecognition(ctx, b, language); err != nil {
		return err
	}
	select {
	case r.wake <- struct{}{}:
	default:
	}
	return nil
}

func pick(langs []string, book string) string {
	code, _, _ := strings.Cut(strings.ToLower(book), "-")
	if l := tesseractCodes[code]; l != "" && slices.Contains(langs, l) {
		return l
	}
	if slices.Contains(langs, "eng") {
		return "eng"
	}
	return langs[0]
}

// tesseractCodes maps a book's language to Tesseract's name for it.
var tesseractCodes = map[string]string{
	"en": "eng", "de": "deu", "fr": "fra", "es": "spa", "it": "ita", "pt": "por", "nl": "nld", "sv": "swe",
	"da": "dan", "nb": "nor", "no": "nor", "fi": "fin", "pl": "pol", "cs": "ces", "ru": "rus", "uk": "ukr",
	"el": "ell", "tr": "tur", "hu": "hun", "ro": "ron", "la": "lat", "ar": "ara", "he": "heb", "hi": "hin",
	"ta": "tam", "ja": "jpn", "ko": "kor", "zh": "chi_sim",
}

// Stop leaves a book where it is; the text found so far stays.
func (r *Recognizer) Stop(ctx context.Context, bookID string) error {
	err := r.store.EndRecognition(ctx, bookID, store.RecognitionStopped, "")
	r.interrupt(bookID)
	return err
}

// Remove deletes the text recognised in a book, stopping first.
func (r *Recognizer) Remove(ctx context.Context, bookID string) error {
	err := r.store.RemoveRecognition(ctx, bookID)
	r.interrupt(bookID)
	return err
}

func (r *Recognizer) interrupt(bookID string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.book == bookID && r.cancel != nil {
		r.cancel()
	}
}

// Run reads waiting books until ctx ends. Ones a restart cut off go on.
func (r *Recognizer) Run(ctx context.Context) {
	if r.program == "" {
		return
	}
	for ctx.Err() == nil {
		id, language, page, err := r.store.NextRecognition(ctx)
		if err == nil {
			r.read(ctx, id, language, page)
			continue
		}
		if !errors.Is(err, store.ErrNotFound) && ctx.Err() == nil {
			r.log.Error("text recognition can't read its queue", "err", err)
		}
		select {
		case <-ctx.Done():
		case <-r.wake:
		case <-time.After(time.Minute):
		}
	}
}

func (r *Recognizer) read(parent context.Context, id, language string, from int) {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	r.mu.Lock()
	r.book, r.cancel = id, cancel
	r.mu.Unlock()
	defer func() {
		r.mu.Lock()
		r.book, r.cancel = "", nil
		r.mu.Unlock()
	}()
	err := r.pages(ctx, id, language, from)
	switch {
	case ctx.Err() != nil: // stopped, or the server is ending: the state says which
	case err != nil:
		r.log.Warn("text recognition failed", "book", id, "err", err)
		message := "The pages could not be read."
		if errors.Is(err, pdfdoc.ErrEncrypted) {
			message = "This PDF needs a password, so its pages can't be read."
		}
		if err := r.store.EndRecognition(parent, id, store.RecognitionFailed, message); err != nil {
			r.log.Error("text recognition can't save its state", "book", id, "err", err)
			r.pause(parent)
		}
	}
}

// pause keeps a failing database from being asked over and over.
func (r *Recognizer) pause(ctx context.Context) {
	select {
	case <-ctx.Done():
	case <-time.After(time.Minute):
	}
}

func (r *Recognizer) pages(ctx context.Context, id, language string, from int) error {
	b, err := r.store.Book(ctx, id)
	if err != nil {
		return err
	}
	root, ok := r.scanner.Root(b.LibraryID)
	if !ok {
		return fmt.Errorf("library %d not configured", b.LibraryID)
	}
	file := filepath.Join(root.Path, filepath.FromSlash(b.RelPath))
	failed := 0
	for page := from + 1; page <= b.PageCount; page++ {
		text, err := r.page(ctx, file, page, language)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, pdfdoc.ErrEncrypted) || errors.Is(err, os.ErrNotExist) {
			return err
		}
		if err != nil {
			// One bad page doesn't end a book, but a run of them does.
			r.log.Warn("a page's text can't be recognised", "book", id, "page", page, "err", err)
			if failed++; failed >= 5 {
				return err
			}
		} else {
			failed = 0
		}
		wanted, err := r.store.SaveRecognised(ctx, b, page, text, library.PagePassages(page, text))
		if err != nil {
			return err
		}
		if !wanted {
			// Changed on disk since it was asked for: its new pages are another matter.
			return r.store.EndRecognition(ctx, id, store.RecognitionStopped, "")
		}
	}
	return r.store.EndRecognition(ctx, id, store.RecognitionDone, "")
}

// page recognises one page; "" when the file has its text already, or it has none.
func (r *Recognizer) page(ctx context.Context, file string, page int, language string) (string, error) {
	own, err := pdfdoc.ReadPage(ctx, file, page-1)
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(own) != "" {
		return "", nil
	}
	picture, err := pdfdoc.RenderPage(ctx, file, page-1, pageWidth)
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(ctx, pageTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, r.program, "stdin", "stdout", "-l", language)
	cmd.Stdin = bytes.NewReader(picture)
	// One core, so reading and page turns stay quick meanwhile.
	cmd.Env = append(os.Environ(), "OMP_THREAD_LIMIT=1")
	var out, problems bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &problems
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("tesseract: %w: %.200s", err, strings.TrimSpace(problems.String()))
	}
	text := strings.TrimSpace(strings.ToValidUTF8(strings.ReplaceAll(out.String(), "\f", ""), ""))
	if len(text) > maxPage {
		text = strings.ToValidUTF8(text[:maxPage], "")
	}
	return text, nil
}
