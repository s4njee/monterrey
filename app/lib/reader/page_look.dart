import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Brightness, contrast, sharpness and greyscale for a comic, for faded scans
/// and e-ink (B8.10): brightness and contrast in percent from −50 to 50,
/// sharpness from 0 (off) to 3 (strong). The same as the web's PageLook.
@immutable
class PageLook {
  const PageLook({
    this.brightness = 0,
    this.contrast = 0,
    this.sharpness = 0,
    this.greyscale = false,
  });

  static const plain = PageLook();
  static const sharpnessLabels = ['Off', 'Light', 'Medium', 'Strong'];

  final int brightness;
  final int contrast;
  final int sharpness;
  final bool greyscale;

  bool get isPlain => this == plain;

  PageLook copyWith({
    int? brightness,
    int? contrast,
    int? sharpness,
    bool? greyscale,
  }) => PageLook(
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    sharpness: sharpness ?? this.sharpness,
    greyscale: greyscale ?? this.greyscale,
  );

  /// As kept in settings: "brightness,contrast,sharpness,greyscale".
  String saved() => '$brightness,$contrast,$sharpness,${greyscale ? 1 : 0}';

  static PageLook parse(String? saved) {
    final parts = saved?.split(',').map(int.tryParse).toList();
    if (parts == null || parts.length != 4 || parts.contains(null)) {
      return plain;
    }
    return PageLook(
      brightness: parts[0]!.clamp(-50, 50),
      contrast: parts[1]!.clamp(-50, 50),
      sharpness: parts[2]!.clamp(0, 3),
      greyscale: parts[3] == 1,
    );
  }

  /// The colour changes as one matrix for [ColorFilter.matrix], applied in
  /// the web's order (brightness, contrast, greyscale); null when there are
  /// none.
  List<double>? get colorMatrix {
    if (brightness == 0 && contrast == 0 && !greyscale) return null;
    var m = _identity;
    if (brightness != 0) {
      final b = 1 + brightness / 100;
      m = _compose(_scale(b, 0), m);
    }
    if (contrast != 0) {
      final c = 1 + contrast / 100;
      m = _compose(_scale(c, 255 * (1 - c) / 2), m);
    }
    if (greyscale) m = _compose(_grey, m);
    return m;
  }

  @override
  bool operator ==(Object other) =>
      other is PageLook &&
      other.brightness == brightness &&
      other.contrast == contrast &&
      other.sharpness == sharpness &&
      other.greyscale == greyscale;

  @override
  int get hashCode => Object.hash(brightness, contrast, sharpness, greyscale);
}

const _identity = <double>[
  1, 0, 0, 0, 0, //
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

List<double> _scale(double k, double offset) => [
  k, 0, 0, 0, offset, //
  0, k, 0, 0, offset,
  0, 0, k, 0, offset,
  0, 0, 0, 1, 0,
];

// Rec. 709 luminance, as CSS grayscale(1).
const _grey = <double>[
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0, 0, 0, 1, 0,
];

/// [a] after [b], for 4×5 colour matrices.
List<double> _compose(List<double> a, List<double> b) {
  final out = List<double>.filled(20, 0);
  for (var row = 0; row < 4; row++) {
    for (var col = 0; col < 5; col++) {
      var sum = col == 4 ? a[row * 5 + 4] : 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[row * 5 + k] * b[k * 5 + col];
      }
      out[row * 5 + col] = sum;
    }
  }
  return out;
}

const _sharpenAmounts = [0.0, 0.25, 0.5, 1.0];

/// Sharpens RGBA pixels with the web's 3×3 kernel: each pixel plus a share of
/// its difference from the four beside it. The outermost pixels stay as they
/// are, and so does alpha.
Uint8List sharpen(Uint8List rgba, int width, int height, int level) {
  final a = _sharpenAmounts[level.clamp(0, 3)];
  final out = Uint8List.fromList(rgba);
  if (a == 0 || width < 3 || height < 3) return out;
  final stride = width * 4;
  final centre = 1 + 4 * a;
  for (var y = 1; y < height - 1; y++) {
    for (var x = 1; x < width - 1; x++) {
      final i = y * stride + x * 4;
      for (var c = 0; c < 3; c++) {
        final p = i + c;
        final v =
            centre * rgba[p] -
            a *
                (rgba[p - 4] +
                    rgba[p + 4] +
                    rgba[p - stride] +
                    rgba[p + stride]);
        out[p] = v < 0 ? 0 : (v > 255 ? 255 : v.round());
      }
    }
  }
  return out;
}

Uint8List _sharpenJob((Uint8List, int, int, int) job) =>
    sharpen(job.$1, job.$2, job.$3, job.$4);

/// A page decoded at most [width] wide and sharpened off the UI thread.
@immutable
class SharpenedImage extends ImageProvider<SharpenedImage> {
  const SharpenedImage(this.bytes, {required this.width, required this.level});
  final Uint8List bytes;
  final int width;
  final int level;

  @override
  Future<SharpenedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(SharpenedImage key, ImageDecoderCallback _) =>
      OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = min(descriptor.width, width);
    final h = max(1, (descriptor.height * w / descriptor.width).round());
    final codec = await descriptor.instantiateCodec(
      targetWidth: w,
      targetHeight: h,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
    final data = await frame.image.toByteData();
    frame.image.dispose();
    if (data == null) throw StateError('The page could not be decoded.');
    final sharp = await compute(_sharpenJob, (
      data.buffer.asUint8List(),
      w,
      h,
      level,
    ));
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      sharp,
      w,
      h,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return ImageInfo(image: await done.future);
  }

  @override
  bool operator ==(Object other) =>
      other is SharpenedImage &&
      identical(other.bytes, bytes) &&
      other.width == width &&
      other.level == level;

  @override
  int get hashCode => Object.hash(identityHashCode(bytes), width, level);
}
