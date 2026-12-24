// Package pdfdoc reads what the library needs from a PDF: its metadata, page
// count and outline, and a picture of its first page for the cover (backlog F1.1).
//
// It runs PDFium compiled to WebAssembly (go-pdfium on wazero), so the server
// stays CGO-free. The runtime is started on the first PDF, not at startup.
package pdfdoc

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/klippa-app/go-pdfium"
	"github.com/klippa-app/go-pdfium/references"
	"github.com/klippa-app/go-pdfium/requests"
	"github.com/klippa-app/go-pdfium/responses"
	"github.com/klippa-app/go-pdfium/webassembly"
	"github.com/tetratelabs/wazero"
	"github.com/tetratelabs/wazero/api"
	"github.com/tetratelabs/wazero/experimental"
)

// Info is what a PDF says about itself.
type Info struct {
	Title, Author, Subject string
	Year                   int // from CreationDate; 0 when absent
	Pages                  int
	Sizes                  []Size // each page's size in points, as displayed (rotation applied)
	// Labels are the page numbers the book prints (its /PageLabels), such as
	// "iv" in the front matter; nil when it has none.
	Labels  []string
	Outline []Entry
	Cover   []byte // JPEG of the first page; nil when it couldn't be drawn
	Text    []PageText
}

type PageText struct {
	Page int // one-based
	Text string
}

// Size is a page's width and height in points (1/72 inch).
type Size struct{ Width, Height float64 }

// Entry is one outline (bookmark) item. Page is 1-based; 0 when it points nowhere
// in this document.
type Entry struct {
	Title    string
	Page     int
	Children []Entry
}

// CoverWidth is the width the first page is drawn at, before the usual cover sizes.
const CoverWidth = 1000

// Timeout bounds one document: a PDF that makes PDFium loop is given up on.
var Timeout = 2 * time.Minute

var (
	once    sync.Once
	pool    pdfium.Pool
	initErr error

	// CacheDir, when set before the first PDF, keeps wazero's compiled PDFium
	// there, so restarts don't compile the 6 MB module again.
	CacheDir string
)

func instance(ctx context.Context) (pdfium.Pdfium, error) {
	once.Do(func() {
		rc := wazero.NewRuntimeConfig().WithCoreFeatures(api.CoreFeaturesV2 | experimental.CoreFeaturesExceptionHandling)
		if CacheDir != "" {
			if cache, err := wazero.NewCompilationCacheWithDir(CacheDir); err == nil {
				rc = rc.WithCompilationCache(cache)
			}
		}
		pool, initErr = webassembly.Init(webassembly.Config{
			MinIdle: 0, MaxIdle: 1, MaxTotal: 4,
			RuntimeConfig: rc,
			// PDFium only ever opens the files it's given; it never writes.
			FSConfig: wazero.NewFSConfig().WithReadOnlyDirMount("/", "/"),
		})
	})
	if initErr != nil {
		return nil, fmt.Errorf("starting PDFium: %w", initErr)
	}
	return pool.GetInstanceWithContext(ctx)
}

// ErrEncrypted is returned for password-protected PDFs.
var ErrEncrypted = errors.New("the PDF is password-protected")

// Inspect opens file and reads its metadata, outline and first page.
func Inspect(ctx context.Context, file string) (*Info, error) {
	return inspectFile(ctx, file, true, false)
}

// InspectQuickly is Inspect without drawing the cover.
func InspectQuickly(ctx context.Context, file string) (*Info, error) {
	return inspectFile(ctx, file, false, false)
}

// InspectWithText includes the selectable text layer without opening the PDF a
// second time. Image-only pages do not produce text and are not OCRed.
func InspectWithText(ctx context.Context, file string) (*Info, error) {
	return inspectFile(ctx, file, true, true)
}

func inspectFile(ctx context.Context, file string, drawn, text bool) (*Info, error) {
	return withPDFium(ctx, file, func(inst pdfium.Pdfium, abs string) (*Info, error) {
		return inspect(inst, abs, drawn, text)
	})
}

// RenderPage draws page index (from 0) as a JPEG width pixels wide, for a
// thumbnail or a reader that can't draw PDFs itself (backlog B8.3).
func RenderPage(ctx context.Context, file string, index, width int) ([]byte, error) {
	return withPDFium(ctx, file, func(inst pdfium.Pdfium, abs string) ([]byte, error) {
		doc, err := inst.OpenDocument(&requests.OpenDocument{FilePath: &abs})
		if err != nil {
			if strings.Contains(strings.ToLower(err.Error()), "password") {
				return nil, ErrEncrypted
			}
			return nil, err
		}
		defer inst.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: doc.Document})
		res, err := inst.RenderToFile(&requests.RenderToFile{
			RenderPageInPixels: &requests.RenderPageInPixels{
				Page: requests.Page{ByIndex: &requests.PageByIndex{Document: doc.Document, Index: index}},
				// Both are upper bounds: the page keeps its shape.
				Width: width, Height: width * 4,
			},
			OutputFormat:  requests.RenderToFileOutputFormatJPG,
			OutputTarget:  requests.RenderToFileOutputTargetBytes,
			OutputQuality: 85,
		})
		if err != nil {
			return nil, err
		}
		if res.ImageBytes == nil {
			return nil, errors.New("PDFium drew nothing")
		}
		return *res.ImageBytes, nil
	})
}

// ReadPage reads page index's (from 0) selectable text, line by line; "" for a scan.
func ReadPage(ctx context.Context, file string, index int) (string, error) {
	return withPDFium(ctx, file, func(inst pdfium.Pdfium, abs string) (string, error) {
		doc, err := inst.OpenDocument(&requests.OpenDocument{FilePath: &abs})
		if err != nil {
			if strings.Contains(strings.ToLower(err.Error()), "password") {
				return "", ErrEncrypted
			}
			return "", err
		}
		defer inst.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: doc.Document})
		return pdfPageText(inst, doc.Document, index, 64<<10), nil
	})
}

// stopWait is how long a call that was stopped may take to finish by itself.
const stopWait = 5 * time.Second

// withPDFium runs fn on a PDFium instance for file, within Timeout: a PDF that
// makes PDFium loop is given up on and its instance thrown away.
func withPDFium[T any](ctx context.Context, file string, fn func(pdfium.Pdfium, string) (T, error)) (T, error) {
	var zero T
	abs, err := filepath.Abs(file)
	if err != nil {
		return zero, err
	}
	if _, err := os.Stat(abs); err != nil {
		return zero, err
	}
	ctx, cancel := context.WithTimeout(ctx, Timeout)
	defer cancel()
	inst, err := instance(ctx)
	if err != nil {
		return zero, err
	}
	type result struct {
		value T
		err   error
	}
	done := make(chan result, 1)
	go func() {
		defer func() {
			if r := recover(); r != nil {
				done <- result{zero, fmt.Errorf("PDFium panic: %v", r)}
			}
		}()
		value, err := fn(inst, abs)
		done <- result{value, err}
	}()
	select {
	case r := <-done:
		_ = inst.Close()
		return r.value, r.err
	case <-ctx.Done():
	}
	// Killing a worker that's still reading pulls its files from under it, so one that
	// was only told to stop gets a moment to finish. A stuck one isn't given back to the pool.
	select {
	case <-done:
		_ = inst.Close()
	case <-time.After(stopWait):
		_ = inst.Kill()
	}
	return zero, fmt.Errorf("reading the PDF took too long: %w", ctx.Err())
}

func inspect(inst pdfium.Pdfium, file string, drawn, text bool) (*Info, error) {
	doc, err := inst.OpenDocument(&requests.OpenDocument{FilePath: &file})
	if err != nil {
		if strings.Contains(strings.ToLower(err.Error()), "password") {
			return nil, ErrEncrypted
		}
		return nil, err
	}
	defer inst.FPDF_CloseDocument(&requests.FPDF_CloseDocument{Document: doc.Document})

	count, err := inst.FPDF_GetPageCount(&requests.FPDF_GetPageCount{Document: doc.Document})
	if err != nil {
		return nil, err
	}
	if count.PageCount < 1 {
		return nil, errors.New("the PDF has no pages")
	}
	info := &Info{Pages: count.PageCount, Sizes: make([]Size, count.PageCount)}
	for i := range info.Sizes {
		size, err := inst.FPDF_GetPageSizeByIndex(&requests.FPDF_GetPageSizeByIndex{Document: doc.Document, Index: i})
		if err != nil {
			return nil, fmt.Errorf("page %d: %w", i+1, err)
		}
		info.Sizes[i] = Size{size.Width, size.Height}
	}

	info.Labels = pageLabels(inst, doc.Document, info.Pages)

	if meta, err := inst.GetMetaData(&requests.GetMetaData{Document: doc.Document}); err == nil {
		for _, t := range meta.Tags {
			v := strings.TrimSpace(t.Value)
			switch t.Tag {
			case "Title":
				info.Title = v
			case "Author":
				info.Author = v
			case "Subject":
				info.Subject = v
			case "CreationDate":
				info.Year = pdfYear(v)
			}
		}
	}
	if marks, err := inst.GetBookmarks(&requests.GetBookmarks{Document: doc.Document}); err == nil {
		info.Outline = outline(marks.Bookmarks, info.Pages, 0)
	}
	if drawn {
		info.Cover = cover(inst, doc.Document)
	}
	if text {
		// Don't spend the whole inspection deadline indexing one document.
		until, remaining := time.Now().Add(30*time.Second), 8<<20
		for i := 0; i < info.Pages && remaining > 0 && time.Now().Before(until); i++ {
			plain := pdfPageText(inst, doc.Document, i, min(64<<10, remaining/4+1))
			if plain != "" {
				info.Text = append(info.Text, PageText{Page: i + 1, Text: plain})
				remaining -= len(plain)
			}
		}
	}
	return info, nil
}

// pageLabels reads the printed page numbers. Nil when the PDF has none, or
// when they are just 1, 2, 3, which says nothing the page count doesn't.
func pageLabels(inst pdfium.Pdfium, doc references.FPDF_DOCUMENT, pages int) []string {
	labels := make([]string, pages)
	plain := true
	for i := range labels {
		got, err := inst.FPDF_GetPageLabel(&requests.FPDF_GetPageLabel{Document: doc, Page: i})
		if err != nil {
			return nil
		}
		labels[i] = strings.TrimSpace(got.Label)
		if labels[i] == "" {
			labels[i] = strconv.Itoa(i + 1)
		}
		plain = plain && labels[i] == strconv.Itoa(i+1)
	}
	if plain {
		return nil
	}
	return labels
}

func pdfPageText(inst pdfium.Pdfium, doc references.FPDF_DOCUMENT, index, limit int) string {
	page, err := inst.FPDF_LoadPage(&requests.FPDF_LoadPage{Document: doc, Index: index})
	if err != nil {
		return ""
	}
	defer inst.FPDF_ClosePage(&requests.FPDF_ClosePage{Page: page.Page})
	text, err := inst.FPDFText_LoadPage(&requests.FPDFText_LoadPage{Page: requests.Page{ByReference: &page.Page}})
	if err != nil {
		return ""
	}
	defer inst.FPDFText_ClosePage(&requests.FPDFText_ClosePage{TextPage: text.TextPage})
	count, err := inst.FPDFText_CountChars(&requests.FPDFText_CountChars{TextPage: text.TextPage})
	if err != nil || count.Count < 1 {
		return ""
	}
	result, err := inst.FPDFText_GetText(&requests.FPDFText_GetText{TextPage: text.TextPage, Count: min(count.Count, limit)})
	if err != nil {
		return ""
	}
	return result.Text
}

func cover(inst pdfium.Pdfium, doc references.FPDF_DOCUMENT) []byte {
	res, err := inst.RenderToFile(&requests.RenderToFile{
		RenderPageInPixels: &requests.RenderPageInPixels{
			Page:  requests.Page{ByIndex: &requests.PageByIndex{Document: doc, Index: 0}},
			Width: CoverWidth, Height: CoverWidth * 2,
		},
		OutputFormat:  requests.RenderToFileOutputFormatJPG,
		OutputTarget:  requests.RenderToFileOutputTargetBytes,
		OutputQuality: 88,
	})
	if err != nil || res.ImageBytes == nil {
		return nil
	}
	return *res.ImageBytes
}

// outline converts bookmarks, dropping ones that point outside the document. A
// deep or cyclic outline is cut off rather than followed forever.
func outline(marks []responses.GetBookmarksBookmark, pages, depth int) []Entry {
	if depth > 8 {
		return nil
	}
	var out []Entry
	for _, m := range marks {
		page := 0
		switch {
		case m.DestInfo != nil:
			page = m.DestInfo.PageIndex + 1
		case m.ActionInfo != nil && m.ActionInfo.DestInfo != nil:
			page = m.ActionInfo.DestInfo.PageIndex + 1
		}
		if page < 1 || page > pages {
			page = 0
		}
		e := Entry{Title: strings.TrimSpace(m.Title), Page: page, Children: outline(m.Children, pages, depth+1)}
		if e.Title == "" || (e.Page == 0 && len(e.Children) == 0) {
			continue
		}
		if e.Page == 0 {
			e.Page = e.Children[0].Page
		}
		out = append(out, e)
	}
	return out
}

// pdfYear reads the year from a PDF date ("D:20230115120000+01'00'").
func pdfYear(s string) int {
	s = strings.TrimPrefix(s, "D:")
	if len(s) < 4 {
		return 0
	}
	y, err := strconv.Atoi(s[:4])
	if err != nil || y < 1000 || y > 9999 {
		return 0
	}
	return y
}
