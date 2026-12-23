package library

import (
	"image"
	"math"
)

// shrink scales img down to w by h with the same Catmull-Rom filter as x/image/draw, in whole
// numbers and on a JPEG's own planes. On a small machine, that's most of the time that a comic
// page or a cover takes. It returns nil for the kinds of image it doesn't know.
func shrink(img image.Image, w, h int) image.Image {
	b := img.Bounds()
	if b.Min != (image.Point{}) {
		return nil
	}
	sx, sy := float64(b.Dx())/float64(w), float64(b.Dy())/float64(h)
	size := image.Rect(0, 0, w, h)
	switch src := img.(type) {
	case *image.Gray:
		dst := image.NewGray(size)
		resample(dst.Pix, dst.Stride, w, h, src.Pix, src.Stride, b.Dx(), b.Dy(), 1, sx, sy)
		return dst
	case *image.RGBA:
		dst := image.NewRGBA(size)
		resample(dst.Pix, dst.Stride, w, h, src.Pix, src.Stride, b.Dx(), b.Dy(), 4, sx, sy)
		return dst
	case *image.YCbCr:
		// JPEGs are written with colour at half size, so it's scaled straight to that.
		dst := image.NewYCbCr(size, image.YCbCrSubsampleRatio420)
		resample(dst.Y, dst.YStride, w, h, src.Y, src.YStride, b.Dx(), b.Dy(), 1, sx, sy)
		across, down := subsampling(src.SubsampleRatio)
		if across == 0 {
			return nil
		}
		cw, ch := (b.Dx()+across-1)/across, (b.Dy()+down-1)/down
		csx, csy := sx*2/float64(across), sy*2/float64(down)
		resample(dst.Cb, dst.CStride, (w+1)/2, (h+1)/2, src.Cb, src.CStride, cw, ch, 1, csx, csy)
		resample(dst.Cr, dst.CStride, (w+1)/2, (h+1)/2, src.Cr, src.CStride, cw, ch, 1, csx, csy)
		return dst
	}
	return nil
}

// subsampling is how many pixels share a colour sample, across and down.
func subsampling(r image.YCbCrSubsampleRatio) (across, down int) {
	switch r {
	case image.YCbCrSubsampleRatio444:
		return 1, 1
	case image.YCbCrSubsampleRatio422:
		return 2, 1
	case image.YCbCrSubsampleRatio420:
		return 2, 2
	case image.YCbCrSubsampleRatio440:
		return 1, 2
	case image.YCbCrSubsampleRatio411:
		return 4, 1
	case image.YCbCrSubsampleRatio410:
		return 4, 2
	}
	return 0, 0
}

const (
	weightBits = 14 // weights add up to 1 << weightBits
	extraBits  = 6  // kept between the two passes; a sample and its overshoot fit an int16
)

// span is the source samples that make one destination sample.
type span struct {
	from    int
	weights []int32
}

// spans works out the filter for n samples, each covering `scale` of the srcN.
func spans(n, srcN int, scale float64) []span {
	stretch := max(scale, 1)
	out := make([]span, n)
	for i := range out {
		centre := (float64(i)+.5)*scale - .5
		from := min(max(int(math.Ceil(centre-2*stretch)), 0), srcN-1)
		to := max(min(int(math.Floor(centre+2*stretch)), srcN-1), from)
		weights, sum := make([]float64, to-from+1), 0.0
		for k := range weights {
			weights[k] = catmullRom(math.Abs(float64(from+k)-centre) / stretch)
			sum += weights[k]
		}
		s := span{from: from, weights: make([]int32, len(weights))}
		if sum == 0 { // past the last sample: repeat it
			s.weights[len(weights)-1] = 1 << weightBits
			out[i] = s
			continue
		}
		left, biggest := int32(1<<weightBits), 0
		for k, w := range weights {
			s.weights[k] = int32(math.Round(w / sum * (1 << weightBits)))
			left -= s.weights[k]
			if s.weights[k] > s.weights[biggest] {
				biggest = k
			}
		}
		s.weights[biggest] += left // what rounding lost, so that flat colour stays as it is
		out[i] = s
	}
	return out
}

func catmullRom(t float64) float64 {
	switch {
	case t < 1:
		return (1.5*t-2.5)*t*t + 1
	case t < 2:
		return ((-.5*t+2.5)*t-4)*t + 2
	}
	return 0
}

// resample scales a plane of `ch` interleaved channels: each row across, then the rows down.
func resample(dst []byte, dstStride, dw, dh int, src []byte, srcStride, sw, sh, ch int, sx, sy float64) {
	across, down := spans(dw, sw, sx), spans(dh, sh, sy)
	row := dw * ch
	mid := make([]int16, row*sh)
	const round = 1 << (weightBits - extraBits - 1)
	for y := range sh {
		in, out := src[y*srcStride:][:sw*ch], mid[y*row:][:row]
		for x, s := range across {
			for c := range ch {
				sum := int32(round)
				if ch == 1 {
					for k, v := range in[s.from:][:len(s.weights)] {
						sum += int32(v) * s.weights[k]
					}
				} else {
					i := s.from*ch + c
					for _, w := range s.weights {
						sum += int32(in[i]) * w
						i += ch
					}
				}
				out[x*ch+c] = int16(sum >> (weightBits - extraBits))
			}
		}
	}
	sums := make([]int32, row)
	for y, s := range down {
		for i := range sums {
			sums[i] = 1 << (weightBits + extraBits - 1)
		}
		for k, w := range s.weights {
			if w == 0 {
				continue
			}
			for i, v := range mid[(s.from+k)*row:][:row] {
				sums[i] += int32(v) * w
			}
		}
		out := dst[y*dstStride:][:row]
		for i, v := range sums {
			out[i] = uint8(min(max(v>>(weightBits+extraBits), 0), 255))
		}
	}
}
