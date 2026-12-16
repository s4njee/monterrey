//go:build !race

package httpapi

// raceEnabled skips the timing checks: the race detector makes code several times slower.
const raceEnabled = false
