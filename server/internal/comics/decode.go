package comics

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"image"
	"io"
	"path"
	"runtime"
	"strings"
)

// avifSlots caps concurrent AVIF decodes: each runs libavif in its own WASM
// instance (about 100 MB while it decodes, about 250 ms a page).
var avifSlots = make(chan struct{}, max(1, min(4, runtime.NumCPU()/2)))

// Decode decodes a page or cover image in any format the server reads, AVIF
// included.
func Decode(r io.Reader) (image.Image, error) {
	br := bufio.NewReader(r)
	if head, _ := br.Peek(12); isAVIF(head) {
		avifSlots <- struct{}{}
		defer func() { <-avifSlots }()
	}
	img, _, err := image.Decode(br)
	return img, err
}

func isAVIF(head []byte) bool {
	return len(head) >= 12 && string(head[4:8]) == "ftyp" && (bytes.Equal(head[8:12], []byte("avif")) || bytes.Equal(head[8:12], []byte("avis")))
}

// IsAVIF reports a page that's AVIF by its name. Not every app can show AVIF, so
// pages resized for apps, and comics downloaded for them, are JPEG.
func IsAVIF(name string) bool { return strings.EqualFold(path.Ext(name), ".avif") }

// avifHeader is how much of an AVIF page is read for its size: the boxes before
// the image data, which are a few hundred bytes unless there's a large ICC profile
// or Exif block.
const avifHeader = 64 << 10

// avifSize finds an AVIF image's size in its ispe (image spatial extent) boxes,
// taking the largest, since a thumbnail or alpha plane has its own.
func avifSize(head []byte) (width, height int, ok bool) {
	var walk func(b []byte)
	walk = func(b []byte) {
		for len(b) >= 8 {
			size := int(binary.BigEndian.Uint32(b))
			typ := string(b[4:8])
			hdr := 8
			if size == 1 && len(b) >= 16 {
				size, hdr = int(binary.BigEndian.Uint64(b[8:])), 16
			} else if size == 0 {
				size = len(b)
			}
			if size < hdr || size > len(b) {
				size = len(b) // truncated: look inside what there is
			}
			body := b[hdr:size]
			switch typ {
			case "meta":
				if len(body) >= 4 {
					walk(body[4:]) // a full box: version and flags first
				}
			case "iprp", "ipco":
				walk(body)
			case "ispe":
				if len(body) >= 12 {
					w, h := int(binary.BigEndian.Uint32(body[4:])), int(binary.BigEndian.Uint32(body[8:]))
					if w*h > width*height {
						width, height, ok = w, h, true
					}
				}
			}
			b = b[size:]
		}
	}
	walk(head)
	return width, height, ok
}
