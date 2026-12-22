import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/pages/shelf_items.dart';

/// The shelf fits any window (B5.6): a small cover once overflowed its cell.
void main() {
  test('every cell holds its cover and the line under it', () {
    for (var width = 240.0; width <= 1366; width += 13) {
      for (final cover in [90.0, 110.0, 160.0, 240.0]) {
        final grid = shelfGrid(
          width,
          cover: cover,
          spacing: 14,
        ) as SliverGridDelegateWithFixedCrossAxisCount;
        final cell =
            (width - 14 * (grid.crossAxisCount - 1)) / grid.crossAxisCount;
        expect(grid.mainAxisExtent, greaterThanOrEqualTo(cell * 1.5 + 7));
      }
    }
  });
}
