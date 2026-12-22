package httpapi

import (
	"errors"
	"net/http"
	"strconv"

	"monterrey/server/internal/pdfdoc"
	"monterrey/server/internal/recognize"
	"monterrey/server/internal/store"
)

func (a *api) loadPDF(w http.ResponseWriter, r *http.Request) (*store.BookWithState, bool) {
	b, ok := a.loadBook(w, r)
	if ok && b.Format != "pdf" {
		writeError(w, http.StatusBadRequest, "only PDFs have pages of text")
		return nil, false
	}
	return b, ok
}

// pageText is one page of a PDF as text, for readers' text view (B6.7): the
// file's own, else what was recognised on a scan (B6.8).
func (a *api) pageText(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadPDF(w, r)
	if !ok {
		return
	}
	page, err := strconv.Atoi(r.PathValue("page"))
	if err != nil || page < 1 || page > b.PageCount {
		writeError(w, http.StatusNotFound, "not found")
		return
	}
	source := "recognised"
	text, err := a.Store.RecognisedPage(r.Context(), b.ID, page)
	if err == nil && text == "" {
		source = "file"
		var path string
		if path, _, err = a.bookPath(r, b); err == nil {
			text, err = pdfdoc.ReadPage(r.Context(), path, page-1)
		}
		if errors.Is(err, pdfdoc.ErrEncrypted) {
			text, err = "", nil
		}
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	if text == "" {
		source = "none"
	}
	writeJSON(w, http.StatusOK, map[string]any{"page": page, "text": text, "source": source})
}

// recognition says whether scans can be read here, and how far this one is.
func (a *api) recognition(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadPDF(w, r)
	if !ok {
		return
	}
	a.writeRecognition(w, r, b)
}

func (a *api) writeRecognition(w http.ResponseWriter, r *http.Request, b *store.BookWithState) {
	langs := a.Recognizer.Languages()
	if langs == nil {
		langs = []string{}
	}
	out := struct {
		Available bool     `json:"available"`
		Languages []string `json:"languages"`
		Pages     int      `json:"pages"`
		*store.Recognition
	}{len(langs) > 0, langs, b.PageCount, nil}
	state, err := a.Store.Recognition(r.Context(), b.ID)
	if err != nil && !errors.Is(err, store.ErrNotFound) {
		a.internal(w, r, err)
		return
	}
	if state == nil {
		state = &store.Recognition{State: "none"}
	}
	out.Recognition = state
	writeJSON(w, http.StatusOK, out)
}

func (a *api) adminRecognise(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadPDF(w, r)
	if !ok {
		return
	}
	var req struct {
		Language string `json:"language"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	err := a.Recognizer.Request(r.Context(), b.Book, req.Language)
	switch {
	case errors.Is(err, recognize.ErrUnavailable):
		writeError(w, http.StatusConflict, "Tesseract isn't installed on the server, so scans can't be read.")
	case errors.Is(err, recognize.ErrLanguage):
		writeError(w, http.StatusBadRequest, "The server's Tesseract doesn't have this language.")
	case err != nil:
		a.internal(w, r, err)
	default:
		a.writeRecognition(w, r, b)
	}
}

// Stopping and deleting work without Tesseract too, for text kept from when it
// was there.
func (a *api) adminStopRecognition(w http.ResponseWriter, r *http.Request) {
	a.endRecognition(w, r, false)
}

func (a *api) adminRemoveRecognition(w http.ResponseWriter, r *http.Request) {
	a.endRecognition(w, r, true)
}

func (a *api) endRecognition(w http.ResponseWriter, r *http.Request, remove bool) {
	b, ok := a.loadPDF(w, r)
	if !ok {
		return
	}
	var err error
	switch {
	case a.Recognizer == nil && remove:
		err = a.Store.RemoveRecognition(r.Context(), b.ID)
	case a.Recognizer == nil:
		err = a.Store.EndRecognition(r.Context(), b.ID, store.RecognitionStopped, "")
	case remove:
		err = a.Recognizer.Remove(r.Context(), b.ID)
	default:
		err = a.Recognizer.Stop(r.Context(), b.ID)
	}
	if err != nil {
		a.internal(w, r, err)
		return
	}
	a.writeRecognition(w, r, b)
}
