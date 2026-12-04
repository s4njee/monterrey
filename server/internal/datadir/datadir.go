// Package datadir looks after the server's data folder: one server per folder at a
// time, and how much room is left on its disk.
package datadir

import "errors"

// LockFile is created in the data folder and held while a server (or a restore) uses it.
const LockFile = "monterrey.lock"

// ErrLocked means another process holds the data folder.
var ErrLocked = errors.New("another Monterrey server is using this data folder")
