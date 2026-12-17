package library

import (
	"errors"
	"strings"

	"monterrey/server/internal/comics"
	"monterrey/server/internal/pdfdoc"
	"monterrey/server/internal/rwpm"
)

// ErrEmpty is returned for a book file with no bytes in it.
var ErrEmpty = errors.New("the file is empty")

// scanReason says why a file can't be listed, in words for the person running
// the server (Admin shows it beside the file, backlog-v1.md L7.2): what is
// wrong, then what to do. The parser's own words follow in brackets when they
// add something, for a bug report.
func scanReason(format string, err error) string {
	known := map[error]string{
		ErrEmpty:            "The file is empty. Copy the book again.",
		rwpm.ErrProtected:   "The book is protected by DRM, and Cafe doesn't open protected books. Add a copy without DRM.",
		pdfdoc.ErrEncrypted: "The PDF needs a password. Add a copy without one.",
		comics.ErrNoPages:   "The archive has no page images.",
		comics.ErrNotComic:  "The file isn't a ZIP or RAR archive. Check that it is a comic, or rename it.",
	}
	for e, reason := range known {
		if errors.Is(err, e) {
			return reason
		}
	}
	detail := err.Error()
	if len(detail) > 200 {
		detail = detail[:200] + "…"
	}
	switch {
	case strings.Contains(detail, "took too long"):
		return "Reading the file took too long. It may be very large or damaged. (" + detail + ")"
	case format == "epub":
		return "The file isn't a readable EPUB. It may be damaged, cut short or another kind of file. Add a complete copy. (" + detail + ")"
	case format == "pdf":
		return "The file isn't a readable PDF. It may be damaged or cut short. Add a complete copy. (" + detail + ")"
	default:
		return "The file can't be read. (" + detail + ")"
	}
}
