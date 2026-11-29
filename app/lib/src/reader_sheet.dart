// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';

/// What reader view looks like, as reader.js takes it. [dark] decides the
/// "auto" theme.
Map<String, Object> readerStyle(AppSettings s, {required bool dark}) => {
  'font': s.readerFont,
  'size': s.readerSize,
  'width': s.readerWidth,
  'theme': s.readerTheme == 'auto' ? (dark ? 'dark' : 'light') : s.readerTheme,
};

/// Reader view controls: font, text size, line width and colours, and a
/// button back to the page. Changes apply at once (the page listens to the
/// settings).
class ReaderSheet extends StatelessWidget {
  const ReaderSheet({super.key, required this.settings, required this.onClose});
  final AppSettings settings;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final s = settings;
        Widget choice(
          String label,
          Map<String, String> choices,
          String value,
          ValueChanged<String> set,
        ) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  for (final MapEntry(:key, :value) in choices.entries)
                    ButtonSegment(value: key, label: Text(value)),
                ],
                selected: {value},
                onSelectionChanged: (v) => set(v.first),
              ),
            ],
          ),
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                  child: Text(
                    'Reader view',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                choice(
                  'Font',
                  AppSettings.readerFonts,
                  s.readerFont,
                  (v) => s.readerFont = v,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Text(
                    'Text size',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                Row(
                  children: [
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Smaller text',
                      icon: const Icon(Icons.text_decrease),
                      onPressed: s.readerSize > 14
                          ? () => s.readerSize = s.readerSize - 1
                          : null,
                    ),
                    Expanded(
                      child: Slider(
                        value: s.readerSize.toDouble(),
                        min: 14,
                        max: 28,
                        divisions: 14,
                        label: '${s.readerSize}',
                        onChanged: (v) => s.readerSize = v.round(),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Larger text',
                      icon: const Icon(Icons.text_increase),
                      onPressed: s.readerSize < 28
                          ? () => s.readerSize = s.readerSize + 1
                          : null,
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
                choice(
                  'Line width',
                  AppSettings.readerWidths,
                  s.readerWidth,
                  (v) => s.readerWidth = v,
                ),
                choice(
                  'Colours',
                  AppSettings.readerThemes,
                  s.readerTheme,
                  (v) => s.readerTheme = v,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.close),
                    label: const Text('Close reader view'),
                    onPressed: onClose,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
