// Package dictionary installs StarDict dictionaries (backlog B4.6) and looks
// words up in them. An installed one is a small SQLite file, the same that the
// app keeps for reading offline and the desktop makes for itself.
package dictionary

import (
	"regexp"
	"strings"
)

// Key is how a word is filed: lower case, with straight apostrophes and
// single spaces. The rules and their cases are in design/lookup.json.
func Key(word string) string {
	word = strings.NewReplacer("’", "'", "‘", "'").Replace(strings.ToLower(word))
	return strings.Join(strings.Fields(word), " ")
}

var (
	english    = regexp.MustCompile(`^[a-z]+('s|')?$`)
	shortSound = regexp.MustCompile(`[^aeiou][aeiou][^aeiou]$`)
)

// Forms are the keys to look a selected word up by, best first: the word,
// then the ones it may be an English ending of.
func Forms(term string) []string {
	key := Key(term)
	forms := []string{key}
	if !english.MatchString(key) {
		return forms
	}
	add := func(form string) {
		if len(form) < 2 {
			return
		}
		for _, f := range forms {
			if f == form {
				return
			}
		}
		forms = append(forms, form)
	}
	single := func(stem string) {
		n := len(stem)
		if n > 2 && stem[n-1] == stem[n-2] && !strings.ContainsRune("aeiou", rune(stem[n-1])) {
			add(stem[:n-1])
		}
	}
	w := strings.TrimSuffix(strings.TrimSuffix(key, "'s"), "'")
	add(w)
	n := len(w)
	switch {
	case strings.HasSuffix(w, "s") && !strings.HasSuffix(w, "ss") && n > 3:
		if strings.HasSuffix(w, "ies") && n > 4 {
			add(w[:n-3] + "y")
		}
		add(w[:n-1])
		if strings.HasSuffix(w, "es") {
			add(w[:n-2])
		}
	case strings.HasSuffix(w, "ed") && n > 3:
		if strings.HasSuffix(w, "ied") && n > 4 {
			add(w[:n-3] + "y")
		}
		add(w[:n-1])
		add(w[:n-2])
		single(w[:n-2])
	case strings.HasSuffix(w, "ing") && n > 4:
		stem := w[:n-3]
		if shortSound.MatchString(stem) {
			add(stem + "e")
			add(stem)
		} else {
			add(stem)
			add(stem + "e")
		}
		single(stem)
	}
	return forms
}
