// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';

/// The audio mixer: every tab with sound, each with its own volume, mute
/// and play/pause, like a desktop volume mixer.
class MixerSheet extends StatelessWidget {
  const MixerSheet({super.key, required this.browser, this.onOpenTab});
  final BrowserController browser;

  /// Tapping a tab's name shows that tab.
  final void Function(TabState tab)? onOpenTab;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: browser,
      builder: (context, _) {
        final tabs = browser.soundTabs;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 12),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    'Sound',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (tabs.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Text(
                      'Nothing is playing. Tabs that play sound show up here.',
                    ),
                  ),
                for (final t in tabs)
                  _MixerRow(
                    key: ValueKey(t.id),
                    tab: t,
                    browser: browser,
                    onOpen: onOpenTab == null ? null : () => onOpenTab!(t),
                  ),
                if (tabs.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Text(
                      'The volume works for video and audio players. Some '
                      'games and web apps only follow mute.',
                      style: Theme.of(context).textTheme.bodySmall,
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

/// Name for a tab in the mixer: what plays, else the page.
String mixerTitle(TabState t) {
  if (t.mediaTitle.trim().isNotEmpty) return t.mediaTitle.trim();
  return t.label;
}

class _MixerRow extends StatelessWidget {
  const _MixerRow({
    super.key,
    required this.tab,
    required this.browser,
    this.onOpen,
  });
  final TabState tab;
  final BrowserController browser;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(tab.url)?.host.replaceFirst('www.', '') ?? '';
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: tab.playing ? 'Pause' : 'Play',
                icon: Icon(
                  tab.playing ? Icons.pause_circle : Icons.play_circle,
                ),
                onPressed: () => browser.mediaControl(
                  tab.id,
                  tab.playing ? 'pause' : 'play',
                ),
              ),
              Expanded(
                child: InkWell(
                  onTap: onOpen,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        mixerTitle(tab),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          if (tab.private) 'Private',
                          if (host.isNotEmpty) host,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: tab.private ? scheme.tertiary : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: tab.muted ? 'Unmute' : 'Mute',
                icon: Icon(tab.muted ? Icons.volume_off : Icons.volume_up),
                onPressed: () => browser.setMuted(tab.id, !tab.muted),
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Slider(
                  value: tab.volume.toDouble(),
                  max: 100,
                  divisions: 20,
                  label: '${tab.volume} %',
                  semanticFormatterCallback: (v) => '${v.round()} percent',
                  onChanged: tab.muted
                      ? null
                      : (v) => browser.setVolume(tab.id, v.round()),
                ),
              ),
              SizedBox(
                width: 48,
                child: Text(
                  tab.muted ? 'Muted' : '${tab.volume} %',
                  textAlign: TextAlign.end,
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ],
      ),
    );
  }
}

/// The floating mixer button over Bacchus: small and see-through, it
/// fades when not touched, can be dragged, and rests against the nearer
/// side. Shown only while a tab plays.
class MixerBubble extends StatefulWidget {
  const MixerBubble({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  State<MixerBubble> createState() => _MixerBubbleState();
}

class _MixerBubbleState extends State<MixerBubble> {
  static const size = 44.0;

  /// Position as a share of the free space (0..1 each way); null: default.
  Offset? _at;
  bool _faded = false;
  bool _dragging = false;
  Timer? _fade;

  @override
  void initState() {
    super.initState();
    _fadeLater();
  }

  @override
  void dispose() {
    _fade?.cancel();
    super.dispose();
  }

  /// Fades 3 s after the last touch.
  void _fadeLater() {
    _fade?.cancel();
    _fade = Timer(const Duration(seconds: 3), () {
      if (mounted && !_dragging) setState(() => _faded = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final freeW = (box.maxWidth - size).clamp(1.0, double.infinity);
        final freeH = (box.maxHeight - size).clamp(1.0, double.infinity);
        final at = _at ?? const Offset(1, 0.6);
        return Stack(
          children: [
            AnimatedPositioned(
              duration: _dragging
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
              left: at.dx * freeW,
              top: at.dy * freeH,
              child: GestureDetector(
                onTap: () {
                  setState(() => _faded = false);
                  _fadeLater();
                  widget.onTap();
                },
                onPanStart: (_) {
                  _fade?.cancel();
                  setState(() {
                    _dragging = true;
                    _faded = false;
                  });
                },
                onPanUpdate: (d) => setState(() {
                  final now = _at ?? at;
                  _at = Offset(
                    (now.dx + d.delta.dx / freeW).clamp(0.0, 1.0),
                    (now.dy + d.delta.dy / freeH).clamp(0.0, 1.0),
                  );
                }),
                onPanEnd: (_) {
                  setState(() {
                    _dragging = false;
                    final now = _at ?? at;
                    // Rest against the nearer side.
                    _at = Offset(now.dx < 0.5 ? 0 : 1, now.dy);
                  });
                  _fadeLater();
                },
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 400),
                  opacity: _faded ? 0.35 : 0.85,
                  child: Semantics(
                    button: true,
                    label: 'Audio mixer',
                    child: Container(
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Theme.of(context).colorScheme.inverseSurface,
                        boxShadow: const [
                          BoxShadow(blurRadius: 4, color: Color(0x40000000)),
                        ],
                      ),
                      child: Icon(
                        Icons.graphic_eq,
                        size: 22,
                        color: Theme.of(context).colorScheme.onInverseSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
