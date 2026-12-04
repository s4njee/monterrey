//go:build !unix

package datadir

import "errors"

// Lock is a no-op where file locks aren't available; the server runs on Linux.
func Lock(dir string) (release func(), err error) { return func() {}, nil }

// Space is not available on this platform.
func Space(path string) (free, total uint64, err error) {
	return 0, 0, errors.New("disk space is not available on this platform")
}
