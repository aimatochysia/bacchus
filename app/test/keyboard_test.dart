import 'package:bacchus/src/keyboard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('address: first tap selects all, next tap places the caret', (
    tester,
  ) async {
    final c = TextEditingController(text: 'example.com/abc');
    final f = FocusNode();
    selectAllOnFocus(f, c);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: TextField(
                controller: c,
                focusNode: f,
                keyboardType: TextInputType.none,
              ),
            ),
          ),
        ),
      ),
    );
    final field = find.byType(TextField);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(
      c.selection,
      TextSelection(baseOffset: 0, extentOffset: c.text.length),
    );

    // Wait out the double-tap window, then tap near the start.
    await tester.pump(const Duration(milliseconds: 600));
    final box = tester.getRect(field);
    await tester.tapAt(Offset(box.left + 14, box.center.dy));
    await tester.pumpAndSettle();
    expect(c.selection.isCollapsed, isTrue);
    expect(c.selection.baseOffset, lessThan(c.text.length));

    // Built-in keyboard text goes in at the caret, not over everything.
    final at = c.selection.baseOffset;
    editController(c, insert: 'X');
    expect(c.text, 'example.com/abc'.replaceRange(at, at, 'X'));
    expect(c.text.length, 'example.com/abc'.length + 1);
  });

  test('wordsBack counts words with URL punctuation as separators', () {
    expect(wordsBack('example.com/path', 1), 4);
    expect(wordsBack('example.com/path', 2), 'com/path'.length);
    expect(wordsBack('example.com/path', 3), 'example.com/path'.length);
    expect(wordsBack('example.com/path', 9), 'example.com/path'.length);
    expect(wordsBack('hello world  ', 1), 'world  '.length);
    expect(wordsBack('abc', 0), 0);
  });

  test('backspace swipe selects back from the caret, then deletes', () {
    final c = TextEditingController(text: 'one two three');
    sweepController(c, 7, 1); // caret after "two"
    expect(c.selection.textInside(c.text), 'two');
    sweepController(c, 7, 2);
    expect(c.selection.textInside(c.text), 'one two');
    sweepController(c, 7, 0);
    expect(c.selection, const TextSelection.collapsed(offset: 7));
    sweepController(c, 7, 1);
    editController(c, delete: true);
    expect(c.text, 'one  three');
  });
}
