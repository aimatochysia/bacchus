// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'look.dart';

/// A row of accent colours to pick from.
class AccentPicker extends StatelessWidget {
  const AccentPicker({super.key, required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final MapEntry(key: argb, value: name)
            in AppSettings.accents.entries)
          Semantics(
            selected: argb == value,
            button: true,
            label: name,
            child: Tooltip(
              message: name,
              child: InkResponse(
                onTap: () => onChanged(argb),
                radius: 22,
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Color(argb),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: argb == value
                          ? scheme.onSurface
                          : scheme.outlineVariant,
                      width: argb == value ? 3 : 1,
                    ),
                  ),
                  child: argb == value
                      ? const Icon(Icons.check, color: Colors.white, size: 20)
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Settings → Appearance: theme, accent colours, tab view and the new tab
/// page pictures.
class LookSettings extends StatelessWidget {
  const LookSettings({super.key, required this.settings, this.backgrounds});
  final AppSettings settings;
  final Backgrounds? backgrounds;

  Future<void> _pick(BuildContext context, String slot) async {
    final b = backgrounds;
    if (b == null) return;
    try {
      await b.pick(slot);
    } on Object catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not use that picture ($e)')),
        );
      }
    }
  }

  Widget _thumb(String? path) => path == null
      ? const Icon(Icons.wallpaper_outlined)
      : ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.file(
            File(path),
            width: 40,
            height: 40,
            fit: BoxFit.cover,
            cacheWidth: 120,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          ),
        );

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final b = backgrounds;
    Widget segmented(
      String title,
      IconData icon,
      Map<String, String> choices,
      String value,
      ValueChanged<String> set,
    ) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            for (final MapEntry(:key, :value) in choices.entries)
              ButtonSegment(value: key, label: Text(value)),
          ],
          selected: {value},
          onSelectionChanged: (v) => set(v.first),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([s, ?b]),
      builder: (context, _) {
        final normalPic = b?.saved('normal');
        final privatePic = b?.saved('private');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            segmented(
              'Theme',
              Icons.contrast,
              AppSettings.themeModes,
              s.themeMode,
              (v) => s.themeMode = v,
            ),
            ListTile(
              leading: const Icon(Icons.palette_outlined),
              title: const Text('Accent colour'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AccentPicker(
                  value: s.accent,
                  onChanged: (v) => s.accent = v,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.masks_outlined),
              title: const Text('Private tab colour'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: AccentPicker(
                  value: s.privateAccent,
                  onChanged: (v) => s.privateAccent = v,
                ),
              ),
            ),
            if (b != null) ...[
              ListTile(
                leading: _thumb(s.background ? normalPic : null),
                title: const Text('New tab background'),
                subtitle: Text(
                  s.background && normalPic != null
                      ? 'A picture from your gallery, kept in Bacchus only. '
                            'Burn leaves it.'
                      : 'None. Pick a picture from your gallery; '
                            'Bacchus gets only that one picture.',
                ),
                trailing: s.background && normalPic != null
                    ? IconButton(
                        tooltip: 'Remove picture',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => b.remove('normal'),
                      )
                    : null,
                onTap: () => _pick(context, 'normal'),
              ),
              if (s.background && normalPic != null ||
                  s.privateBackground == 'own' && privatePic != null)
                ListTile(
                  contentPadding: const EdgeInsets.only(left: 72, right: 16),
                  title: Text('Dim the picture ${s.backgroundDim}%'),
                  subtitle: Slider(
                    value: s.backgroundDim.toDouble(),
                    max: 80,
                    divisions: 16,
                    label: '${s.backgroundDim}%',
                    onChanged: (v) => s.backgroundDim = v.round(),
                  ),
                ),
              ListTile(
                leading: _thumb(switch (s.privateBackground) {
                  'own' => privatePic,
                  'same' => s.background ? normalPic : null,
                  _ => null,
                }),
                title: const Text('Private tab background'),
                subtitle: Text(
                  AppSettings.privateBackgrounds[s.privateBackground]!,
                ),
                onTap: () async {
                  final v = await showDialog<String>(
                    context: context,
                    builder: (c) => SimpleDialog(
                      title: const Text('Private tab background'),
                      children: [
                        for (final MapEntry(:key, :value)
                            in AppSettings.privateBackgrounds.entries)
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(c, key),
                            child: Row(
                              children: [
                                Icon(
                                  key == s.privateBackground
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_off,
                                  size: 20,
                                ),
                                const SizedBox(width: 12),
                                Text(key == 'own' ? 'Pick a picture…' : value),
                              ],
                            ),
                          ),
                        if (privatePic != null)
                          SimpleDialogOption(
                            onPressed: () => Navigator.pop(c, 'remove'),
                            child: const Row(
                              children: [
                                Icon(Icons.delete_outline, size: 20),
                                SizedBox(width: 12),
                                Text('Remove its own picture'),
                              ],
                            ),
                          ),
                      ],
                    ),
                  );
                  if (!context.mounted || v == null) return;
                  switch (v) {
                    case 'own':
                      // Keeps the old picture if the pick is cancelled.
                      if (privatePic != null) s.privateBackground = 'own';
                      if (!context.mounted) return;
                      await _pick(context, 'private');
                    case 'remove':
                      await b.remove('private');
                    default:
                      s.privateBackground = v;
                  }
                },
              ),
            ],
          ],
        );
      },
    );
  }
}
