// Code generated from design/reading-settings.json by tools/gen_tokens.dart. DO NOT EDIT.

package httpapi

// readingVersion is the settings format: v2 stores only the values a reader chose.
const readingVersion = 2

// textSizePx is the body text size per step, in px at the default 16 px.
var textSizePx = []float64{13.0, 14.0, 15.5, 17.0, 19.0, 21.0, 23.5, 26.0, 29.0, 32.5, 36.0}

// marginChoices maps each margin choice to its target characters per line.
var marginChoices = map[string]int{"minimal": 120, "slim": 95, "narrow": 80, "normal": 66, "wide": 55}

// readingDefaults are the values used for any setting a reader never chose.
var readingDefaults = map[string]any{"pageTheme": "auto", "warmth": 0.0, "font": "literata", "layout": "paged", "lineHeight": 1.65, "margins": "narrow", "justify": true, "hyphens": true, "publisherStyles": false, "darkPdf": true, "paragraphSpacing": 0.0, "letterSpacing": 0.0, "wordSpacing": 0.0}

var pageThemeChoices = []string{"auto", "paper", "sepia", "dusk", "night", "custom"}
var fontChoices = []string{"literata", "newsreader", "sourceSerif", "atkinson", "system", "publisher"}
var layoutChoices = []string{"paged", "scroll"}
var marginsChoices = []string{"minimal", "slim", "narrow", "normal", "wide"}

var warmthRange = [2]float64{0.0, 1.0}
var lineHeightRange = [2]float64{1.2, 2.2}
var paragraphSpacingRange = [2]float64{0.0, 2.0}
var letterSpacingRange = [2]float64{0.0, 0.15}
var wordSpacingRange = [2]float64{0.0, 0.3}

// v1Defaults, v1TextScales and v1Margins describe the M5 format, for migration.
var v1Defaults = map[string]any{"pageTheme": "auto", "warmth": 0.0, "textSize": 3.0, "font": "literata", "layout": "paged", "lineHeight": 1.65, "margins": 1.0, "justify": true, "hyphens": true, "publisherStyles": false}
var v1TextScales = []float64{0.9, 1.0, 1.1, 1.1875, 1.32, 1.48, 1.68}
var v1Margins = []string{"narrow", "normal", "wide", "wide"}
