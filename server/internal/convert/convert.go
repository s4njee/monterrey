// Package convert turns book files Cafe's readers don't open into EPUBs: Kindle and
// FB2 books with Calibre's ebook-convert, when it is installed (backlog B11.4), and
// text, Markdown and web pages by itself (B11.5). The original is never changed; the
// EPUB is kept in the data folder and made again if it goes missing.
package convert

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"

	"monterrey/server/internal/textbook"
)

// The groups of formats that are converted, as a library's settings name them.
const (
	Kindle = "kindle" // MOBI, AZW, AZW3, PRC and FB2, by Calibre
	Text   = "text"   // TXT, Markdown and HTML
)

var (
	ErrNoCalibre = errors.New("converting Kindle and FB2 books needs Calibre, which isn't installed on the server")
	ErrProtected = errors.New("the book is protected by DRM")
	ErrNotBook   = errors.New("the file isn't a readable Kindle or FB2 book")
	ErrFailed    = errors.New("Calibre couldn't convert the book")
)

// patience is how long Calibre has for one book.
const patience = 15 * time.Minute

// GroupOf is the group a file's format is in, or "" when it isn't converted.
func GroupOf(name string) string {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".mobi", ".azw", ".azw3", ".prc", ".fb2", ".fbz":
		return Kindle
	}
	if textbook.KindOf(name) != "" {
		return Text
	}
	return ""
}

// better lists the formats read instead when the same book is beside it in them,
// as in a Calibre library.
var better = map[string][]string{
	".azw3": {".epub"},
	".azw":  {".epub", ".azw3"},
	".mobi": {".epub", ".azw3", ".azw"},
	".prc":  {".epub", ".azw3", ".azw", ".mobi"},
	".fb2":  {".epub", ".azw3", ".azw", ".mobi", ".prc"},
	".fbz":  {".epub", ".azw3", ".azw", ".mobi", ".prc", ".fb2"},
}

// HasBetter reports whether the same book is beside this file in a format that is
// read instead.
func HasBetter(file string) bool {
	ext := filepath.Ext(file)
	stem := strings.TrimSuffix(file, ext)
	formats := better[strings.ToLower(ext)]
	if GroupOf(file) == Text {
		formats = []string{".epub", ".pdf", ".azw3", ".azw", ".mobi", ".prc", ".fb2", ".fbz", ".cbz", ".cbr", ".cb7", ".cbt"}
	}
	for _, e := range formats {
		for _, e := range []string{e, strings.ToUpper(e)} {
			if st, err := os.Stat(stem + e); err == nil && st.Mode().IsRegular() {
				return true
			}
		}
	}
	return false
}

// Converter keeps the EPUBs it makes in a folder.
type Converter struct {
	dir     string
	program string // set, or "" to look for it
	slots   chan struct{}

	mu   sync.Mutex
	busy map[string]*sync.Mutex
}

// New keeps EPUBs in dir. program is ebook-convert's path; "" finds an installed one.
func New(dir, program string) *Converter {
	// Calibre uses about a core and a few hundred MB for each book.
	return &Converter{dir: dir, program: program, slots: make(chan struct{}, max(1, min(2, runtime.NumCPU()/2))), busy: map[string]*sync.Mutex{}}
}

// Calibre is the ebook-convert that would run, or "".
func (c *Converter) Calibre() string {
	if c.program != "" {
		if p, err := exec.LookPath(c.program); err == nil {
			return p
		}
		return ""
	}
	for _, p := range []string{"ebook-convert", "/opt/calibre/ebook-convert", "/Applications/calibre.app/Contents/MacOS/ebook-convert"} {
		if p, err := exec.LookPath(p); err == nil {
			return p
		}
	}
	return ""
}

func (c *Converter) path(file, fingerprint string) string {
	if GroupOf(file) == Text {
		return filepath.Join(c.dir, fmt.Sprintf("%s-t%d.epub", fingerprint, textbook.Version))
	}
	return filepath.Join(c.dir, fingerprint+"-c.epub")
}

// EPUB is the file's book as an EPUB, made now if it hasn't been.
func (c *Converter) EPUB(ctx context.Context, file, fingerprint string) (string, error) {
	out := c.path(file, fingerprint)
	if _, err := os.Stat(out); err == nil {
		return out, nil
	}
	c.mu.Lock()
	one := c.busy[out]
	if one == nil {
		one = &sync.Mutex{}
		c.busy[out] = one
	}
	c.mu.Unlock()
	one.Lock()
	defer func() {
		one.Unlock()
		c.mu.Lock()
		delete(c.busy, out)
		c.mu.Unlock()
	}()
	if _, err := os.Stat(out); err == nil {
		return out, nil
	}
	if err := os.MkdirAll(c.dir, 0o755); err != nil {
		return "", err
	}
	tmp, err := os.MkdirTemp(c.dir, ".making-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(tmp)
	made := filepath.Join(tmp, "book.epub")
	if GroupOf(file) == Text {
		err = c.text(file, fingerprint, made)
	} else {
		err = c.calibre(ctx, file, tmp, made)
	}
	if err != nil {
		return "", err
	}
	return out, os.Rename(made, out)
}

func (c *Converter) text(file, fingerprint, made string) error {
	st, err := os.Stat(file)
	if err != nil {
		return err
	}
	if st.Size() > textbook.MaxBytes {
		return textbook.ErrTooLarge
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return err
	}
	// Pictures come from the file's own folder; a link out of it isn't followed.
	folder, err := os.OpenRoot(filepath.Dir(file))
	if err != nil {
		return err
	}
	defer folder.Close()
	b, err := textbook.Read(filepath.Base(file), data, func(name string) ([]byte, error) {
		f, err := folder.Open(name)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		return io.ReadAll(io.LimitReader(f, 33<<20))
	})
	if err != nil {
		return err
	}
	out, err := os.Create(made)
	if err != nil {
		return err
	}
	return errors.Join(b.WriteEPUB(out, "urn:cafe:text:"+fingerprint), out.Close())
}

var lastLine = regexp.MustCompile(`[^\n]*\S[^\n]*\s*$`)

func (c *Converter) calibre(ctx context.Context, file, tmp, made string) error {
	if err := Check(file); err != nil {
		return err
	}
	program := c.Calibre()
	if program == "" {
		return ErrNoCalibre
	}
	select {
	case c.slots <- struct{}{}:
		defer func() { <-c.slots }()
	case <-ctx.Done():
		return ctx.Err()
	}
	ctx, stop := context.WithTimeout(ctx, patience)
	defer stop()
	file, err := filepath.Abs(file) // a name can't be taken for an option
	if err != nil {
		return err
	}
	said, err := run(ctx, program, tmp, file, made, "--epub-version=3")
	if err != nil && ctx.Err() == nil && strings.Contains(said, "upgrade_to_epub3") {
		// The last step fails for every book in Calibre 7.6 on Python 3.12, which is
		// what Ubuntu 24.04 has. An EPUB 2 reads as well.
		said, err = run(ctx, program, tmp, file, made)
	}
	if ctx.Err() != nil {
		return fmt.Errorf("%w: it took too long", ErrFailed)
	}
	if err != nil {
		if strings.Contains(said, "DRMError") {
			return ErrProtected
		}
		return fmt.Errorf("%w: %s", ErrFailed, strings.TrimSpace(lastLine.FindString(said)))
	}
	if st, err := os.Stat(made); err != nil || st.Size() == 0 {
		return fmt.Errorf("%w: it made no file", ErrFailed)
	}
	return nil
}

func run(ctx context.Context, program, tmp, file, made string, options ...string) (string, error) {
	cmd := exec.CommandContext(ctx, program, append([]string{file, made, "--no-default-epub-cover"}, options...)...)
	// Nothing of the server's settings, and nowhere but its own folder to write.
	cmd.Dir = tmp
	cmd.Env = []string{
		"PATH=" + os.Getenv("PATH"), "LANG=C.UTF-8", "HOME=" + tmp, "TMPDIR=" + tmp, "QT_QPA_PLATFORM=offscreen",
		"CALIBRE_CONFIG_DIRECTORY=" + filepath.Join(tmp, "config"), "CALIBRE_TEMP_DIR=" + tmp, "CALIBRE_NO_NATIVE_FILEDIALOGS=1",
	}
	cmd.WaitDelay = 5 * time.Second
	said, err := cmd.CombinedOutput()
	return string(said), err
}

// Check refuses a Kindle or FB2 file that can't be converted, without running anything.
func Check(file string) error {
	f, err := os.Open(file)
	if err != nil {
		return err
	}
	defer f.Close()
	head := make([]byte, 1024)
	n, _ := io.ReadFull(f, head)
	head = head[:n]
	switch strings.ToLower(filepath.Ext(file)) {
	case ".fb2":
		if n == 0 || !strings.Contains(strings.ReplaceAll(string(head), "\x00", ""), "<") {
			return ErrNotBook
		}
		return nil
	case ".fbz":
		if !strings.HasPrefix(string(head), "PK") {
			return ErrNotBook
		}
		return nil
	}
	// Kindle's newest format, and Topaz: only sold protected.
	if strings.HasPrefix(string(head), "\xeaDRMION\xee") || strings.HasPrefix(string(head), "TPZ") {
		return ErrProtected
	}
	// A Palm database: its first record says how the text is encrypted.
	if n < 86 || (string(head[60:68]) != "BOOKMOBI" && string(head[60:68]) != "TEXtREAd") {
		return ErrNotBook
	}
	first := make([]byte, 14)
	if _, err := f.ReadAt(first, int64(binary.BigEndian.Uint32(head[78:]))); err != nil {
		return ErrNotBook
	}
	if binary.BigEndian.Uint16(first[12:]) != 0 {
		return ErrProtected
	}
	return nil
}

// Sweep removes the EPUBs of files that are gone, once they are a day old. keep
// reports whether a book with this fingerprint is still known.
func (c *Converter) Sweep(keep func(fingerprint string) bool) {
	entries, err := os.ReadDir(c.dir)
	if err != nil {
		return
	}
	for _, e := range entries {
		info, err := e.Info()
		if err != nil || time.Since(info.ModTime()) < 24*time.Hour {
			continue
		}
		fp, _, _ := strings.Cut(e.Name(), "-")
		if strings.HasPrefix(e.Name(), ".making-") || !keep(fp) {
			_ = os.RemoveAll(filepath.Join(c.dir, e.Name()))
		}
	}
}
