package httpapi

import (
	"os"
	"sync"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/store"
)

// readAheadPages is how many pages after the one served are made ready (B8.4).
const readAheadPages = 3

// pageWarmer prepares the pages after the one a reader is on, so the next turn
// finds them ready: resized pages go into the page cache, and a solid RAR
// decompresses them into its Archives entry while the reader looks at this one.
// At most two pages are prepared at once and eight wait their turn; past that
// a turn prepares nothing, since readers are asking faster than the work goes.
type pageWarmer struct {
	mu   sync.Mutex
	busy map[string]bool
	slot chan struct{}
	wg   sync.WaitGroup
}

func newPageWarmer() *pageWarmer {
	return &pageWarmer{busy: map[string]bool{}, slot: make(chan struct{}, 2)}
}

// readAhead prepares pages n+1 to n+3 of b at width.
func (a *api) readAhead(b *store.BookWithState, src string, n, width int, pse bool) {
	if a.Background.Err() != nil {
		return
	}
	sniffed, solid := false, false
	for k := n + 1; k <= n+readAheadPages && k < len(b.Pages); k++ {
		pg := b.Pages[k]
		resize := resizes(pg, width, pse)
		if resize {
			if _, err := os.Stat(a.PageCache.File(b.ID, resizedName(b, k, width))); err == nil {
				continue
			}
		} else {
			// Stored pages of a ZIP or a plain RAR are quick to read when asked
			// for; only a solid RAR gains from reading them now.
			if !sniffed {
				kind, _ := comics.Sniff(src)
				sniffed, solid = true, kind == comics.RAR
			}
			if !solid {
				return
			}
		}
		key := resizedName(b, k, width)
		a.warm.mu.Lock()
		if a.warm.busy[key] {
			a.warm.mu.Unlock()
			continue
		}
		if len(a.warm.busy) >= cap(a.warm.slot)+8 {
			a.warm.mu.Unlock()
			return
		}
		a.warm.busy[key] = true
		a.warm.mu.Unlock()
		a.warm.wg.Add(1)
		go func() {
			a.warm.slot <- struct{}{}
			defer func() {
				a.warm.mu.Lock()
				delete(a.warm.busy, key)
				a.warm.mu.Unlock()
				<-a.warm.slot
				a.warm.wg.Done()
			}()
			if resize {
				if _, err := a.resizePage(b, src, k, width); err != nil {
					a.log.Debug("page not prepared", "book", b.ID, "page", k, "err", err)
				}
				return
			}
			a.Archives.Read(src, pg.Name)
		}()
	}
}
