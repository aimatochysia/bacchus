// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/native.dart';

/// The built-in keyboard (docs/PLAN.md 3.9). Layout and key handling are in
/// the Rust core (core/keyboard); this only draws keys and forwards presses.
/// No system keyboard sees what is typed, so nothing is learned, synced or
/// sent to a keyboard app's servers.
class RustKeyboard extends StatefulWidget {
  const RustKeyboard({
    super.key,
    required this.core,
    required this.onInsert,
    required this.onDelete,
    required this.onSubmit,
    required this.onHide,
  });
  final NativeCore core;
  final ValueChanged<String> onInsert;
  final VoidCallback onDelete;
  final VoidCallback onSubmit;
  final VoidCallback onHide;

  @override
  State<RustKeyboard> createState() => _RustKeyboardState();
}

class _RustKeyboardState extends State<RustKeyboard> {
  Map<String, dynamic> _layout = const {};

  @override
  void initState() {
    super.initState();
    _layout = Map<String, dynamic>.from(
      widget.core.call('keyboard.reset', {'mode': 'text'}) as Map,
    );
  }

  void _press(int row, int col) {
    HapticFeedback.selectionClick();
    final r = Map<String, dynamic>.from(
      widget.core.call('keyboard.press', {'row': row, 'col': col}) as Map,
    );
    final res = Map<String, dynamic>.from(r['result'] as Map);
    switch (res['action']) {
      case 'insert':
        widget.onInsert(res['text'] as String);
      case 'delete':
        widget.onDelete();
      case 'submit':
        widget.onSubmit();
    }
    setState(() => _layout = Map<String, dynamic>.from(r['layout'] as Map));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = (_layout['rows'] as List? ?? const []).cast<List>();
    final shift = _layout['shift'] as String? ?? 'off';
    Widget key(int r, int c, Map k) {
      final kind = k['kind'] as String;
      final flex = switch (kind) {
        'space' => 5,
        'shift' || 'backspace' || 'enter' || 'symbols' => 2,
        _ => 1,
      };
      final special = kind != 'char' && kind != 'space';
      final Widget label = switch (kind) {
        'shift' => Icon(
          shift == 'caps' ? Icons.keyboard_capslock : Icons.arrow_upward,
          size: 20,
          color: shift == 'off' ? null : scheme.primary,
        ),
        'backspace' => const Icon(Icons.backspace_outlined, size: 20),
        'enter' => const Icon(Icons.keyboard_return, size: 20),
        'space' => const Text(' '),
        _ => Text(k['label'] as String, style: const TextStyle(fontSize: 18)),
      };
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Material(
            color: special
                ? scheme.secondaryContainer
                : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => _press(r, c),
              child: SizedBox(height: 44, child: Center(child: label)),
            ),
          ),
        ),
      );
    }

    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(3, 0, 3, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(width: 8),
                  Icon(
                    Icons.shield_outlined,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Bacchus keyboard',
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Hide keyboard',
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onHide,
                    icon: const Icon(Icons.keyboard_hide_outlined, size: 20),
                  ),
                ],
              ),
              for (var r = 0; r < rows.length; r++)
                Row(
                  children: [
                    for (var c = 0; c < rows[r].length; c++)
                      key(r, c, Map<String, dynamic>.from(rows[r][c] as Map)),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Inserts/deletes in a Flutter text field the way a keyboard would.
void editController(
  TextEditingController c, {
  String? insert,
  bool delete = false,
}) {
  final t = c.text;
  var sel = c.selection;
  if (!sel.isValid) sel = TextSelection.collapsed(offset: t.length);
  if (insert != null) {
    final next = t.replaceRange(sel.start, sel.end, insert);
    c.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: sel.start + insert.length),
    );
  } else if (delete) {
    if (!sel.isCollapsed) {
      c.value = TextEditingValue(
        text: t.replaceRange(sel.start, sel.end, ''),
        selection: TextSelection.collapsed(offset: sel.start),
      );
    } else if (sel.start > 0) {
      final chars = t.substring(0, sel.start).characters;
      final before = chars.skipLast(1).toString();
      c.value = TextEditingValue(
        text: before + t.substring(sel.start),
        selection: TextSelection.collapsed(offset: before.length),
      );
    }
  }
}
