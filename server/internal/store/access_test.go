package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"slices"
	"testing"
)

func TestMinAge(t *testing.T) {
	for rating, want := range map[string]int{
		"": -1, "Unknown": -1, "Rating Pending": -1, "Everyone": 0, "G": 0, "Early Childhood": 0, "Kids to Adults": 6,
		"PG": 8, "Everyone 10+": 10, "Teen": 13, " teen ": 13, "MA15+": 15, "M": 17, "Mature 17+": 17, "R18+": 18,
		"Adults Only 18+": 18, "X18+": 18, "Ages 9-12": 9, "Rated T+": 15, "PG-13": 13, "12A": 12, "ISBN 9781": -1, "for the brave": -1,
	} {
		got := -1
		if age := MinAge(rating); age != nil {
			got = *age
		}
		if got != want {
			t.Errorf("%q is for %d, want %d", rating, got, want)
		}
	}
}

// B14.2: an age limit hides books everywhere a reader finds them.
func TestAgeLimit(t *testing.T) {
	s, ctx := newStore(t), context.Background()
	libs, err := s.SyncLibraries(ctx, []EnvLibrary{{Name: "Books", Root: "/books"}})
	if err != nil {
		t.Fatal(err)
	}
	ids := map[string]string{}
	for i, rating := range []string{"", "Everyone", "Teen", "Mature 17+"} {
		name := "none"
		if rating != "" {
			name = rating
		}
		b := book(libs["Books"], name+".epub", name, string(rune('a'+i)))
		b.Credits.AgeRating = rating
		if ids[name], err = s.SaveBook(ctx, b); err != nil {
			t.Fatal(err)
		}
	}
	u, err := s.CreateUser(ctx, "kit", "hash", false)
	if err != nil {
		t.Fatal(err)
	}
	thirteen := 13
	check := func(what string, access Access, admin bool, want ...string) {
		t.Helper()
		if err := s.UpdateUser(ctx, u.ID, admin, false, access); err != nil {
			t.Fatal(err)
		}
		list, err := s.ListBooks(ctx, ListOptions{UserID: u.ID, Sort: "title", Limit: 10})
		if err != nil {
			t.Fatal(err)
		}
		var got []string
		for _, b := range list.Books {
			got = append(got, b.Title)
		}
		slices.Sort(got)
		slices.Sort(want)
		if !slices.Equal(got, want) {
			t.Errorf("%s: sees %q, want %q", what, got, want)
		}
		for name, id := range ids {
			if _, err := s.BookForUser(ctx, u.ID, id); (err == nil) != slices.Contains(want, name) {
				t.Errorf("%s: opening %q: %v", what, name, err)
			}
		}
		if shelves, err := s.Libraries(ctx, u.ID); err != nil || shelves[0].Books != len(want) {
			t.Errorf("%s: the library counts %d books, want %d (%v)", what, shelves[0].Books, len(want), err)
		}
	}
	check("no limit", ReaderAccess(), false, "none", "Everyone", "Teen", "Mature 17+")
	limited := ReaderAccess()
	limited.MaxAge = &thirteen
	check("13", limited, false, "Everyone", "Teen")
	limited.HideUnrated = false
	check("13 and unrated", limited, false, "none", "Everyone", "Teen")
	check("an admin", limited, true, "none", "Everyone", "Teen", "Mature 17+")
	limited.HideUnrated = true
	check("a reader again", limited, false, "Everyone", "Teen")

	// A rating an admin sets counts at once.
	if err := s.EditBooks(ctx, []string{ids["none"]}, Edit{Set: map[string]json.RawMessage{"ageRating": json.RawMessage(`"PG"`)}}); err != nil {
		t.Fatal(err)
	}
	check("after an edit", limited, false, "none", "Everyone", "Teen")

	// Books from before the migration get their ages from what's stored.
	if _, err := s.DB.ExecContext(ctx, `UPDATE books SET min_age = NULL`); err != nil {
		t.Fatal(err)
	}
	check("before it", limited, false)
	if err := s.tx(ctx, func(tx *sql.Tx) error { return fillAges(ctx, tx) }); err != nil {
		t.Fatal(err)
	}
	check("after it", limited, false, "none", "Everyone", "Teen")
}
