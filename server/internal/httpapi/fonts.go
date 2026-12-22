package httpapi

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"path"
	"regexp"
	"strings"
	"unicode/utf8"

	"golang.org/x/image/font/sfnt"

	"monterrey/server/internal/store"
)

// Fonts an admin uploads for everyone on the server (backlog B3.9). Readers
// pick one as "server:<id>"; the web loads it from /api/fonts/{id}, and the
// app downloads it once and keeps it for offline reading.

const maxFontBytes = 10 << 20

var (
	fontID     = regexp.MustCompile(`^[0-9a-f]{16}$`)
	serverFont = regexp.MustCompile(`^server:[0-9a-f]{16}$`)
	fontTypes  = map[string]string{"ttf": "font/ttf", "otf": "font/otf", "woff2": "font/woff2"}
)

// fontFormat tells a font file by its first bytes.
func fontFormat(data []byte) string {
	switch {
	case bytes.HasPrefix(data, []byte{0, 1, 0, 0}), bytes.HasPrefix(data, []byte("true")):
		return "ttf"
	case bytes.HasPrefix(data, []byte("OTTO")):
		return "otf"
	case bytes.HasPrefix(data, []byte("wOF2")):
		return "woff2"
	}
	return ""
}

// fontFamily is the family a TrueType or OpenType file names: the
// typographic family when it gives one, else the family.
func fontFamily(data []byte) string {
	f, err := sfnt.Parse(data)
	if err != nil {
		return ""
	}
	var b sfnt.Buffer
	for _, id := range []sfnt.NameID{sfnt.NameIDTypographicFamily, sfnt.NameIDFamily} {
		if name, err := f.Name(&b, id); err == nil && strings.TrimSpace(name) != "" {
			return strings.TrimSpace(name)
		}
	}
	return ""
}

// cleanFamily keeps a family name safe to put in CSS and lists.
func cleanFamily(name string) string {
	name = strings.Map(func(r rune) rune {
		if r < ' ' || r == '"' || r == '\\' || r == '<' || r == '>' || r == ';' || r == '{' || r == '}' {
			return -1
		}
		return r
	}, strings.TrimSpace(name))
	for len(name) > 60 {
		_, size := utf8.DecodeLastRuneInString(name)
		name = name[:len(name)-size]
	}
	return strings.TrimSpace(name)
}

func (a *api) listFonts(w http.ResponseWriter, r *http.Request) {
	fonts, err := a.Store.Fonts(r.Context())
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"fonts": fonts})
}

// fontFile serves a font. Its id is a hash of the file, so it never changes.
func (a *api) fontFile(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !fontID.MatchString(id) {
		writeError(w, http.StatusNotFound, "no such font")
		return
	}
	f, data, err := a.Store.FontFile(r.Context(), id)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "no such font")
		return
	} else if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Content-Type", fontTypes[f.Format])
	w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write(data)
}

// adminUploadFont takes a TTF, OTF or WOFF2 file as the request body. The
// family comes from ?family=, else from the file's names, else ?filename=.
func (a *api) adminUploadFont(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, maxFontBytes)
	data, err := io.ReadAll(r.Body)
	var tooLarge *http.MaxBytesError
	if errors.As(err, &tooLarge) {
		writeError(w, http.StatusRequestEntityTooLarge, "fonts must be 10 MiB or smaller")
		return
	} else if err != nil {
		writeError(w, http.StatusBadRequest, "could not read the font")
		return
	}
	format := fontFormat(data)
	if format == "" {
		writeError(w, http.StatusUnprocessableEntity, "this isn't a TTF, OTF or WOFF2 font")
		return
	}
	family := cleanFamily(r.URL.Query().Get("family"))
	if family == "" && format != "woff2" {
		family = cleanFamily(fontFamily(data))
	}
	if family == "" {
		name := path.Base(strings.ReplaceAll(r.URL.Query().Get("filename"), "\\", "/"))
		family = cleanFamily(strings.TrimSuffix(name, path.Ext(name)))
	}
	if family == "" || family == "." || family == "/" {
		writeError(w, http.StatusBadRequest, "name the font's family")
		return
	}
	sum := sha256.Sum256(data)
	f, err := a.Store.AddFont(r.Context(), store.Font{ID: hex.EncodeToString(sum[:8]), Family: family, Format: format}, data)
	switch {
	case errors.Is(err, store.ErrFontExists):
		writeError(w, http.StatusConflict, err.Error())
	case err != nil:
		a.internal(w, r, err)
	default:
		writeJSON(w, http.StatusCreated, f)
	}
}

func (a *api) adminRemoveFont(w http.ResponseWriter, r *http.Request) {
	found, err := a.Store.RemoveFont(r.Context(), r.PathValue("id"))
	switch {
	case err != nil:
		a.internal(w, r, err)
	case !found:
		writeError(w, http.StatusNotFound, "no such font")
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}
