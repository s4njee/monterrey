import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/pages/library_page.dart';

void main() {
  test('Book Detail sits beside the shelf only in wide landscape (TAB-10)', () {
    // iPad Air 13-inch and an Android tablet in landscape.
    expect(bookDetailBeside(const Size(1366, 1024)), isTrue);
    expect(bookDetailBeside(const Size(1280, 800)), isTrue);
    // The iPad mini in landscape is just over 1000 points.
    expect(bookDetailBeside(const Size(1133, 744)), isTrue);
    // Portrait, even when 1000 wide or more, keeps the full page.
    expect(bookDetailBeside(const Size(1024, 1366)), isFalse);
    expect(bookDetailBeside(const Size(800, 1280)), isFalse);
    // Narrow landscape: phones, Split View halves.
    expect(bookDetailBeside(const Size(932, 430)), isFalse);
    expect(bookDetailBeside(const Size(999, 700)), isFalse);
  });

  test('the pane takes about two fifths of the width, within limits', () {
    expect(bookDetailPaneWidth(1000), 420);
    expect(bookDetailPaneWidth(1133), closeTo(475.9, 0.1));
    expect(bookDetailPaneWidth(1280), closeTo(537.6, 0.1));
    expect(bookDetailPaneWidth(1366), 560);
  });
}
