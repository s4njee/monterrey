import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// [image] decoded no larger than it takes to cover [width] by [height] pixels
/// (B16.4). ResizeImage would fit it inside them instead, and blur a wide
/// cover shown in a tall frame.
class CoveringImage extends ImageProvider<CoveringImageKey> {
  const CoveringImage(this.image, {required this.width, required this.height});

  final ImageProvider image;
  final int width;
  final int height;

  /// [size] rounded up a little, so moving the cover size slider doesn't decode
  /// every cover again at each step.
  factory CoveringImage.at(ImageProvider image, Size size, double ratio) {
    int up(double length) => max(1, (length * ratio / _step).ceil()) * _step;
    return CoveringImage(image, width: up(size.width), height: up(size.height));
  }

  static const _step = 48;

  /// The size to decode an image of [w] by [h] at: never larger than it is.
  static (int, int) target(int w, int h, int width, int height) {
    final scale = min(1.0, max(width / w, height / h));
    return (max(1, (w * scale).round()), max(1, (h * scale).round()));
  }

  @override
  Future<CoveringImageKey> obtainKey(ImageConfiguration configuration) {
    // Kept synchronous where it can be, so a cover in the cache shows in the
    // frame it's built.
    CoveringImageKey key(Object of) => (of: of, width: width, height: height);
    Object? now;
    Future<CoveringImageKey>? later;
    later = image.obtainKey(configuration).then((of) {
      now = of;
      return key(of);
    });
    return now == null ? later : SynchronousFuture(key(now!));
  }

  @override
  ImageStreamCompleter loadImage(
    CoveringImageKey key,
    ImageDecoderCallback decode,
  ) => image.loadImage(
    key.of,
    (buffer, {getTargetSize}) => decode(
      buffer,
      getTargetSize: (w, h) {
        final (width, height) = target(w, h, key.width, key.height);
        return ui.TargetImageSize(width: width, height: height);
      },
    ),
  );

  @override
  bool operator ==(Object other) =>
      other is CoveringImage &&
      other.image == image &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(image, width, height);
}

typedef CoveringImageKey = ({Object of, int width, int height});
