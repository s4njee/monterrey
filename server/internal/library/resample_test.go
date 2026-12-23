package library

import (
	"image"
	"image/color"
	"math/rand/v2"
	"testing"

	"golang.org/x/image/draw"
)

// photo is a picture with soft areas, noise and hard edges.
func photo(w, h int) *image.RGBA {
	r := rand.New(rand.NewPCG(1, 2))
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := color.RGBA{uint8(x * 200 / w), uint8(y * 200 / h), uint8((x + y) % 200), 255}
			if x/20%2 == 0 && y > h/2 {
				c = color.RGBA{255, 255, 255, 255}
			}
			c.R = uint8(min(255, int(c.R)+r.IntN(20)))
			img.SetRGBA(x, y, c)
		}
	}
	return img
}

func off(t *testing.T, a, b image.Image) (mean float64, worst int) {
	t.Helper()
	if a.Bounds() != b.Bounds() {
		t.Fatalf("size %v, want %v", a.Bounds(), b.Bounds())
	}
	n, sum := 0, 0
	for y := range a.Bounds().Dy() {
		for x := range a.Bounds().Dx() {
			p, q := color.RGBAModel.Convert(a.At(x, y)).(color.RGBA), color.RGBAModel.Convert(b.At(x, y)).(color.RGBA)
			for _, d := range []int{int(p.R) - int(q.R), int(p.G) - int(q.G), int(p.B) - int(q.B)} {
				d = max(d, -d)
				n, sum, worst = n+1, sum+d, max(worst, d)
			}
		}
	}
	return float64(sum) / float64(n), worst
}

// The same picture as x/image/draw's filter makes, for each kind of image it takes on.
func TestShrinkMatchesCatmullRom(t *testing.T) {
	src := photo(701, 1003)
	gray := image.NewGray(src.Bounds())
	draw.Draw(gray, gray.Bounds(), src, image.Point{}, draw.Src)
	for _, w := range []int{1, 64, 333, 700} {
		h := max(1, 1003*w/701)
		for name, img := range map[string]image.Image{"rgba": src, "gray": gray} {
			want := image.NewRGBA(image.Rect(0, 0, w, h))
			draw.CatmullRom.Scale(want, want.Bounds(), img, img.Bounds(), draw.Src, nil)
			if mean, worst := off(t, shrink(img, w, h), want); worst > 2 {
				t.Errorf("%s to %d: off by %.2f, at most %d", name, w, mean, worst)
			}
		}
	}
}

// Colour planes of every layout end up in the right place, at odd sizes too.
func TestShrinkColourPlanes(t *testing.T) {
	for ratio := image.YCbCrSubsampleRatio444; ratio <= image.YCbCrSubsampleRatio410; ratio++ {
		src := image.NewYCbCr(image.Rect(0, 0, 401, 603), ratio)
		for y := range 603 {
			for x := range 401 {
				cy, cb, cr := color.RGBToYCbCr(uint8(x/2), uint8(y/3), 90)
				src.Y[src.YOffset(x, y)], src.Cb[src.COffset(x, y)], src.Cr[src.COffset(x, y)] = cy, cb, cr
			}
		}
		for _, w := range []int{99, 400} { // halved colour shows at tiny sizes
			h := max(1, 603*w/401)
			want := image.NewRGBA(image.Rect(0, 0, w, h))
			draw.CatmullRom.Scale(want, want.Bounds(), src, src.Bounds(), draw.Src, nil)
			if mean, worst := off(t, shrink(src, w, h), want); mean > 1.5 || worst > 8 {
				t.Errorf("%v to %d: off by %.2f, at most %d", ratio, w, mean, worst)
			}
		}
	}
}

func TestShrinkLeavesOtherImages(t *testing.T) {
	if got := shrink(image.NewCMYK(image.Rect(0, 0, 9, 9)), 3, 3); got != nil {
		t.Errorf("got %T", got)
	}
	if got := resize(image.NewCMYK(image.Rect(0, 0, 9, 9)), 3); got.Bounds().Dx() != 3 {
		t.Errorf("resize made %v", got.Bounds())
	}
}
