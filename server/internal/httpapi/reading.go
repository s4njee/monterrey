package httpapi

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"slices"
	"strings"
)

// ReaderSettings are the reading settings a reader chose (format v2, backlog R2.7),
// shared by their devices and the web reader. A setting they never chose is
// absent and follows readingDefaults (design/reading-settings.json), so a change
// to a default reaches everyone who never changed it.
type ReaderSettings struct {
	// PageTheme is auto (Paper by day, Night by night) or a fixed palette.
	PageTheme *string `json:"pageTheme,omitempty"`
	// Warmth tints the page from 0 (off) to 1 (2200 K amber).
	Warmth *float64 `json:"warmth,omitempty"`
	// TextSize is a step into textSizePx. Absent: the step closest to the
	// design size times the device's system text scale (backlog R2.1).
	TextSize *int `json:"textSize,omitempty"`
	// Font is a bundled family or "publisher" for the book's own fonts.
	Font *string `json:"font,omitempty"`
	// Layout is paged (page turns) or scroll.
	Layout *string `json:"layout,omitempty"`
	// Margins is narrow, normal or wide: a target line length (backlog R2.3).
	Margins *string `json:"margins,omitempty"`
	// Advanced typography (S5.1.2).
	LineHeight      *float64 `json:"lineHeight,omitempty"`
	Justify         *bool    `json:"justify,omitempty"`
	Hyphens         *bool    `json:"hyphens,omitempty"`
	PublisherStyles *bool    `json:"publisherStyles,omitempty"`
}

func oneOf(v *string, choices []string) bool { return v == nil || slices.Contains(choices, *v) }

func inRange(v *float64, r [2]float64) bool {
	return v == nil || (!math.IsNaN(*v) && *v >= r[0] && *v <= r[1])
}

func (s ReaderSettings) valid() string {
	switch {
	case !oneOf(s.PageTheme, pageThemeChoices):
		return "pageTheme must be one of " + strings.Join(pageThemeChoices, ", ")
	case !inRange(s.Warmth, warmthRange):
		return "warmth must be between 0 and 1"
	case s.TextSize != nil && (*s.TextSize < 0 || *s.TextSize >= len(textSizePx)):
		return fmt.Sprintf("textSize must be between 0 and %d", len(textSizePx)-1)
	case !oneOf(s.Font, fontChoices):
		return "font must be one of " + strings.Join(fontChoices, ", ")
	case !oneOf(s.Layout, layoutChoices):
		return "layout must be one of " + strings.Join(layoutChoices, ", ")
	case !oneOf(s.Margins, marginsChoices):
		return "margins must be one of " + strings.Join(marginsChoices, ", ")
	case !inRange(s.LineHeight, lineHeightRange):
		return "lineHeight must be between 1.2 and 2.2"
	}
	return ""
}

// fromV1 converts settings in the M5 format, where every value was stored. A value
// equal to the old default is taken as never chosen and dropped; the 7 text-size
// and 4 margin steps map onto the nearest v2 choices. Invalid values are dropped.
func fromV1(raw map[string]any) ReaderSettings {
	var s ReaderSettings
	chosen := func(key string) (any, bool) {
		v, ok := raw[key]
		if !ok || v == nil {
			return nil, false
		}
		if n, isNum := v.(float64); isNum {
			if d, _ := v1Defaults[key].(float64); n == d {
				return nil, false
			}
		} else if v == v1Defaults[key] {
			return nil, false
		}
		return v, true
	}
	str := func(key string, choices []string) *string {
		if v, ok := chosen(key); ok {
			if t, _ := v.(string); slices.Contains(choices, t) {
				return &t
			}
		}
		return nil
	}
	num := func(key string, r [2]float64) *float64 {
		if v, ok := chosen(key); ok {
			if n, isNum := v.(float64); isNum && inRange(&n, r) {
				return &n
			}
		}
		return nil
	}
	flag := func(key string) *bool {
		if v, ok := chosen(key); ok {
			if b, isBool := v.(bool); isBool {
				return &b
			}
		}
		return nil
	}
	s.PageTheme = str("pageTheme", pageThemeChoices)
	s.Font = str("font", fontChoices)
	s.Layout = str("layout", layoutChoices)
	s.Warmth = num("warmth", warmthRange)
	s.LineHeight = num("lineHeight", lineHeightRange)
	s.Justify, s.Hyphens, s.PublisherStyles = flag("justify"), flag("hyphens"), flag("publisherStyles")
	if v, ok := chosen("textSize"); ok {
		if n, isNum := v.(float64); isNum && n >= 0 && int(n) < len(v1TextScales) {
			step := nearestTextSize(v1TextScales[int(n)] * 16)
			s.TextSize = &step
		}
	}
	if v, ok := chosen("margins"); ok {
		if n, isNum := v.(float64); isNum && n >= 0 && int(n) < len(v1Margins) {
			m := v1Margins[int(n)]
			s.Margins = &m
		}
	}
	return s
}

// nearestTextSize is the v2 step whose size is closest to px.
func nearestTextSize(px float64) int {
	best := 0
	for i, size := range textSizePx {
		if math.Abs(size-px) < math.Abs(textSizePx[best]-px) {
			best = i
		}
	}
	return best
}

// decodeSettings reads settings in either format: v2 (strict: unknown fields and
// invalid values are errors) or v1, from clients older than R2.7.
func decodeSettings(data []byte, version int) (ReaderSettings, string) {
	if version == readingVersion {
		var s ReaderSettings
		dec := json.NewDecoder(bytes.NewReader(data))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&s); err != nil {
			return s, "invalid settings: " + err.Error()
		}
		return s, s.valid()
	}
	var raw map[string]any
	if err := json.Unmarshal(data, &raw); err != nil {
		return ReaderSettings{}, "invalid settings: " + err.Error()
	}
	for key := range raw {
		if _, known := v1Defaults[key]; !known {
			return ReaderSettings{}, fmt.Sprintf("invalid settings: unknown field %q", key)
		}
	}
	return fromV1(raw), ""
}

type settingsResponse struct {
	// Settings are the values the reader chose; absent ones follow the defaults.
	Settings  ReaderSettings `json:"settings"`
	Version   int            `json:"version"`
	UpdatedAt int64          `json:"updatedAt"` // Unix ms; 0 = never saved
}

// storedSettings is the database payload. Payloads without "v" are v1 (M5).
type storedSettings struct {
	V int `json:"v"`
	ReaderSettings
}

func (a *api) readSettings(r *http.Request) (settingsResponse, error) {
	st, err := a.Store.ReaderSettings(r.Context(), currentUser(r).ID)
	if err != nil {
		return settingsResponse{}, err
	}
	out := settingsResponse{Version: readingVersion, UpdatedAt: st.UpdatedAt}
	if st.Payload != "" {
		var probe struct{ V int }
		_ = json.Unmarshal([]byte(st.Payload), &probe)
		if probe.V == readingVersion {
			_ = json.Unmarshal([]byte(st.Payload), &out.Settings)
		} else {
			var raw map[string]any
			_ = json.Unmarshal([]byte(st.Payload), &raw)
			out.Settings = fromV1(raw)
		}
	}
	return out, nil
}

func (a *api) getSettings(w http.ResponseWriter, r *http.Request) {
	out, err := a.readSettings(r)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// putSettings saves settings if they're newer than the stored ones (last write
// wins by updatedAt) and returns the settings in effect. Clients send the values
// the reader chose with "version": 2; a request without a version is the v1
// format and is converted.
func (a *api) putSettings(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Settings  json.RawMessage `json:"settings"`
		Version   int             `json:"version"`
		UpdatedAt int64           `json:"updatedAt"`
	}
	if !readJSON(w, r, &req) || !validClientTime(w, req.UpdatedAt) {
		return
	}
	if req.Version != 0 && req.Version != readingVersion {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("settings version must be %d", readingVersion))
		return
	}
	s, msg := decodeSettings(req.Settings, req.Version)
	if msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	payload, _ := json.Marshal(storedSettings{V: readingVersion, ReaderSettings: s})
	if _, err := a.Store.SaveReaderSettings(r.Context(), currentUser(r).ID, string(payload), req.UpdatedAt); err != nil {
		a.internal(w, r, err)
		return
	}
	a.getSettings(w, r)
}

// Reading-speed samples outside this range are discarded as skims or pauses.
const (
	minSampleWPM = 60
	maxSampleWPM = 1200
	// Pauses longer than this aren't reading (plan S5.4.1).
	maxSampleSeconds = 5 * 60
	minSampleSeconds = 3
)

// postReadingSpeed records page-dwell samples: words on the pages turned over
// seconds spent. Clients send batches; implausible samples are dropped.
func (a *api) postReadingSpeed(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Samples []struct {
			Words   float64 `json:"words"`
			Seconds float64 `json:"seconds"`
		} `json:"samples"`
	}
	if !readJSON(w, r, &req) {
		return
	}
	if len(req.Samples) > 500 {
		writeError(w, http.StatusBadRequest, "send at most 500 samples at a time")
		return
	}
	var wpm []float64
	for _, s := range req.Samples {
		if s.Seconds < minSampleSeconds || s.Seconds > maxSampleSeconds || s.Words <= 0 || math.IsNaN(s.Words) {
			continue
		}
		v := s.Words / (s.Seconds / 60)
		if v >= minSampleWPM && v <= maxSampleWPM {
			wpm = append(wpm, v)
		}
	}
	u := currentUser(r)
	if err := a.Store.AddReadingSamples(r.Context(), u.ID, wpm); err != nil {
		a.internal(w, r, err)
		return
	}
	speed, n, err := a.Store.ReadingSpeed(r.Context(), u.ID)
	if err != nil {
		a.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"accepted": len(wpm), "wordsPerMinute": math.Round(speed), "samples": n})
}

// readingSpeed returns the current user's words per minute (default 250).
func (a *api) readingSpeed(r *http.Request) float64 {
	speed, _, err := a.Store.ReadingSpeed(r.Context(), currentUser(r).ID)
	if err != nil || speed <= 0 {
		return WordsPerMinute
	}
	return speed
}
