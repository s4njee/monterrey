package httpapi

import (
	"net/http"
	"strings"
	"unicode/utf8"
)

// Words a reader looked up and chose to keep (backlog B4.7). Each belongs to
// the book it was found in, and syncs as kind "word".

// maxWordBox is the last box of the flash cards (design/words.json).
const maxWordBox = 6

func (a *api) listWords(w http.ResponseWriter, r *http.Request) {
	words, err := a.Store.Words(r.Context(), currentUser(r).ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"words": words})
}

func (a *api) putWord(w http.ResponseWriter, r *http.Request) {
	b, ok := a.loadBook(w, r)
	if !ok {
		return
	}
	id := r.PathValue("wordId")
	if !highlightID.MatchString(id) {
		writeError(w, http.StatusBadRequest, "a valid word id is required")
		return
	}
	var req struct {
		Word      string `json:"word"`
		Meaning   string `json:"meaning"`
		Sentence  string `json:"sentence"`
		Language  string `json:"language"`
		Box       int    `json:"box"`
		Due       int64  `json:"due"`
		CreatedAt int64  `json:"createdAt"`
		Deleted   bool   `json:"deleted"`
		UpdatedAt int64  `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	value := map[string]any{"deleted": req.Deleted}
	if !req.Deleted {
		word := strings.TrimSpace(req.Word)
		if word == "" || utf8.RuneCountInString(word) > 60 || len(req.Meaning) > 16000 || len(req.Sentence) > 4000 ||
			len(req.Language) > 35 || req.Box < 0 || req.Box > maxWordBox || req.Due < 0 || req.CreatedAt < 0 {
			writeError(w, http.StatusBadRequest, "a kept word needs its text, of at most 60 characters")
			return
		}
		value["word"], value["meaning"], value["sentence"] = word, strings.TrimSpace(req.Meaning), strings.TrimSpace(req.Sentence)
		value["language"], value["box"], value["due"], value["createdAt"] = req.Language, req.Box, req.Due, req.CreatedAt
	}
	a.putSyncItem(w, r, b.ID, "word", id, req.UpdatedAt, value)
}
