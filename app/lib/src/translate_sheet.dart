// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';

/// Plain words for Gecko's translation errors.
String translateErrorText(String error) {
  final e = error.toLowerCase();
  if (e.isEmpty) return '';
  if (e.contains('download') || e.contains('retrieve')) {
    return "The language couldn't be downloaded. Check the connection and try again.";
  }
  if (e.contains('not_supported') || e.contains('not supported')) {
    return "This language can't be translated yet.";
  }
  if (e.contains('engine')) {
    return "The translator couldn't start on this phone.";
  }
  if (e.contains('restore')) return "The original page couldn't be restored.";
  return "The page couldn't be translated.";
}

/// "12.3 MB".
String megabytes(int bytes) {
  final mb = bytes / (1024 * 1024);
  return '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
}

/// Pick the language to translate into: the page's user language if Gecko
/// gave one, else the first preferred one Gecko can translate into.
String pickTarget(TranslateInfo info, String userLang, String from) {
  bool ok(String c) => info.to.any((l) => l.code == c);
  if (userLang.isNotEmpty && ok(userLang) && userLang != from) return userLang;
  for (final p in info.preferred) {
    if (ok(p) && baseLanguage(p) != baseLanguage(from)) return p;
    final base = baseLanguage(p);
    if (ok(base) && base != baseLanguage(from)) return base;
  }
  for (final l in info.to) {
    if (baseLanguage(l.code) != baseLanguage(from)) return l.code;
  }
  return info.to.isEmpty ? 'en' : info.to.first.code;
}

/// The translate sheet for one tab: from and to, the download it needs,
/// translate or show the original, and the always/never choices.
class TranslateSheet extends StatefulWidget {
  const TranslateSheet({super.key, required this.browser, required this.tab});
  final BrowserController browser;
  final TabState tab;

  @override
  State<TranslateSheet> createState() => _TranslateSheetState();
}

class _TranslateSheetState extends State<TranslateSheet> {
  TranslateInfo? _info;
  String _from = '';
  String _to = '';
  int _download = 0;
  String _setting = 'offer';
  bool _neverSite = false;
  String _error = '';
  bool _asking = false;

  BrowserController get _b => widget.browser;
  TabState get _t => widget.tab;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    TranslateInfo info;
    try {
      info = await _b.translateInfo();
    } on Object catch (e) {
      info = TranslateInfo(supported: false, error: '$e');
    }
    if (!mounted) return;
    var from = _t.translateFrom.isNotEmpty
        ? _t.translateFrom
        : _t.translateDocLang;
    if (from.isEmpty || !info.from.any((l) => l.code == from)) {
      final base = baseLanguage(from);
      from = info.from.any((l) => l.code == base)
          ? base
          : (info.from.isEmpty ? '' : info.from.first.code);
    }
    final to = _t.translateTo.isNotEmpty
        ? _t.translateTo
        : pickTarget(info, _t.translateUserLang, from);
    setState(() {
      _info = info;
      _from = from;
      _to = to;
    });
    await _loadChoices();
    await _size();
  }

  Future<void> _loadChoices() async {
    if (_from.isEmpty) return;
    try {
      final all = await _b.translateLanguageSettings();
      final never = _t.private ? false : await _b.translateNeverSite(_t.id);
      if (!mounted) return;
      setState(() {
        _setting = all[_from] ?? all[baseLanguage(_from)] ?? 'offer';
        _neverSite = never;
      });
    } on Object {
      // Leave the defaults.
    }
  }

  Future<void> _size() async {
    if (_from.isEmpty || _to.isEmpty || _from == _to) return;
    try {
      final n = await _b.translateDownloadSize(_from, _to);
      if (mounted) setState(() => _download = n);
    } on Object {
      if (mounted) setState(() => _download = 0);
    }
  }

  Future<void> _translate() async {
    setState(() {
      _asking = true;
      _error = '';
    });
    try {
      await _b.translatePage(_t.id, _from, _to);
    } on PlatformException catch (e) {
      _error = translateErrorText(e.message ?? e.code);
    } on Object {
      _error = translateErrorText('unknown');
    }
    if (mounted) setState(() => _asking = false);
  }

  Future<void> _restore() async {
    try {
      await _b.translateRestore(_t.id);
    } on Object {
      if (mounted) setState(() => _error = translateErrorText('restore'));
    }
  }

  Future<void> _setLanguage(String v) async {
    setState(() => _setting = v);
    try {
      await _b.translateSetLanguage(_from, v);
    } on Object {
      // The switch shows what was asked; Gecko keeps what it had.
    }
  }

  Future<void> _setNeverSite(bool v) async {
    setState(() => _neverSite = v);
    try {
      await _b.translateSetNeverSite(_t.id, v);
    } on Object {
      // As above.
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final text = Theme.of(context).textTheme;
    if (info == null) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (!info.supported || info.from.isEmpty || info.to.isEmpty) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Text(
            info.supported
                ? "The list of languages couldn't be loaded. Check the connection and try again."
                : "Translation isn't available on this phone: the translator needs a newer processor.",
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: _b,
      builder: (context, _) {
        final busy =
            _asking ||
            (_t.translated && !_t.translateVisible && _error.isEmpty);
        final pageError = translateErrorText(_t.translateError);
        final fromName = info.name(_from);
        DropdownButtonFormField<String> pick(
          String label,
          List<TranslateLanguage> langs,
          String value,
          ValueChanged<String> set,
        ) {
          final sorted = [...langs]..sort((a, b) => a.name.compareTo(b.name));
          return DropdownButtonFormField<String>(
            initialValue: langs.any((l) => l.code == value) ? value : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, isDense: true),
            items: [
              for (final l in sorted)
                DropdownMenuItem(value: l.code, child: Text(l.name)),
            ],
            onChanged: (v) {
              if (v == null) return;
              set(v);
            },
          );
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Translate page', style: text.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Translated on this phone. The page text is never sent anywhere.',
                  style: text.bodySmall,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: pick('From', info.from, _from, (v) {
                        setState(() => _from = v);
                        _loadChoices();
                        _size();
                      }),
                    ),
                    IconButton(
                      tooltip: 'Swap languages',
                      icon: const Icon(Icons.swap_horiz),
                      onPressed:
                          info.from.any((l) => l.code == _to) &&
                              info.to.any((l) => l.code == _from)
                          ? () {
                              setState(() {
                                final f = _from;
                                _from = _to;
                                _to = f;
                              });
                              _loadChoices();
                              _size();
                            }
                          : null,
                    ),
                    Expanded(
                      child: pick('To', info.to, _to, (v) {
                        setState(() => _to = v);
                        _size();
                      }),
                    ),
                  ],
                ),
                if (_download > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Downloads ${megabytes(_download)} once, from Mozilla. '
                      'After that this language works offline.',
                      style: text.bodySmall,
                    ),
                  ),
                if (busy)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _t.translateEngineReady
                                ? 'Translating…'
                                : 'Getting the translator ready…',
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_error.isNotEmpty || pageError.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      _error.isNotEmpty ? _error : pageError,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (_t.translated)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _restore,
                          child: const Text('Show original'),
                        ),
                      ),
                    if (_t.translated) const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.translate),
                        label: Text(
                          _t.translated ? 'Translate again' : 'Translate',
                        ),
                        onPressed: busy || _from.isEmpty || _from == _to
                            ? null
                            : _translate,
                      ),
                    ),
                  ],
                ),
                const Divider(height: 24),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Always translate $fromName'),
                  value: _setting == 'always',
                  onChanged: (v) => _setLanguage(v ? 'always' : 'offer'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Never offer to translate $fromName'),
                  value: _setting == 'never',
                  onChanged: (v) => _setLanguage(v ? 'never' : 'offer'),
                ),
                // A private tab never leaves a trace of the site it is on.
                if (!_t.private)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Never translate this site'),
                    value: _neverSite,
                    onChanged: _setNeverSite,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Settings → Translation: downloaded languages, per-language choices and
/// sites never translated.
class TranslationSettingsScreen extends StatefulWidget {
  const TranslationSettingsScreen({super.key, required this.browser});
  final BrowserController browser;

  @override
  State<TranslationSettingsScreen> createState() =>
      _TranslationSettingsScreenState();
}

class _TranslationSettingsScreenState extends State<TranslationSettingsScreen> {
  TranslateInfo? _info;
  List<TranslateModel> _models = const [];
  Map<String, String> _languages = const {};
  List<String> _sites = const [];
  String _error = '';
  final _working = <String>{};

  BrowserController get _b => widget.browser;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final info = await _b.translateInfo();
      final models = info.supported
          ? await _b.translateModels()
          : const <TranslateModel>[];
      final langs = info.supported
          ? await _b.translateLanguageSettings()
          : const <String, String>{};
      final sites = info.supported
          ? await _b.translateNeverSites()
          : const <String>[];
      if (!mounted) return;
      setState(() {
        _info = info;
        _models = [...models]..sort((a, b) => a.name.compareTo(b.name));
        _languages = langs;
        _sites = sites;
        _error = '';
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _model(String? code, {required bool download}) async {
    setState(() => _working.add(code ?? '*'));
    try {
      await _b.translateModel(code, download: download);
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(translateErrorText(e.message ?? e.code))),
        );
      }
    } on Object {
      // Reloading shows what happened.
    }
    _working.remove(code ?? '*');
    await _load();
  }

  Future<void> _confirmDeleteAll() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete all languages?'),
        content: const Text('Translating again downloads each language again.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (go == true) await _model(null, download: false);
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final text = Theme.of(context).textTheme;
    Widget header(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        t,
        style: text.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
    final downloaded = _models.where((m) => m.downloaded).toList();
    final more = _models.where((m) => !m.downloaded).toList();
    final chosen = _languages.entries.where((e) => e.value != 'offer').toList()
      ..sort(
        (a, b) =>
            (info?.name(a.key) ?? a.key).compareTo(info?.name(b.key) ?? b.key),
      );
    return Scaffold(
      appBar: AppBar(title: const Text('Translation')),
      body: info == null && _error.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(
                    "Pages are translated on this phone by Firefox's translator. "
                    'Each language is downloaded once from Mozilla, then works offline. '
                    'The page text is never sent anywhere.',
                  ),
                ),
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_error),
                  ),
                if (info != null && !info.supported)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      "Translation isn't available on this phone: the translator needs a newer processor.",
                    ),
                  ),
                if (info != null && info.supported) ...[
                  header('Downloaded languages'),
                  if (downloaded.isEmpty)
                    const ListTile(title: Text('None yet')),
                  for (final m in downloaded)
                    ListTile(
                      leading: const Icon(Icons.download_done),
                      title: Text(m.name),
                      subtitle: Text(megabytes(m.size)),
                      trailing: _working.contains(m.code)
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : IconButton(
                              tooltip: 'Delete ${m.name}',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _model(m.code, download: false),
                            ),
                    ),
                  if (downloaded.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          icon: const Icon(Icons.delete_sweep_outlined),
                          label: const Text('Delete all languages'),
                          onPressed: _working.isEmpty
                              ? _confirmDeleteAll
                              : null,
                        ),
                      ),
                    ),
                  if (more.isNotEmpty)
                    ExpansionTile(
                      title: const Text('Download a language for offline use'),
                      children: [
                        for (final m in more)
                          ListTile(
                            title: Text(m.name),
                            subtitle: Text(megabytes(m.size)),
                            trailing: _working.contains(m.code)
                                ? const SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : IconButton(
                                    tooltip: 'Download ${m.name}',
                                    icon: const Icon(Icons.download_outlined),
                                    onPressed: () =>
                                        _model(m.code, download: true),
                                  ),
                          ),
                      ],
                    ),
                  header('Languages'),
                  if (chosen.isEmpty)
                    const ListTile(
                      title: Text('Every language: offer to translate'),
                      subtitle: Text(
                        'Choose "Always" or "Never" for a language from the translate button.',
                      ),
                    ),
                  for (final e in chosen)
                    ListTile(
                      title: Text(info.name(e.key)),
                      trailing: DropdownButton<String>(
                        value: e.value,
                        items: const [
                          DropdownMenuItem(
                            value: 'always',
                            child: Text('Always translate'),
                          ),
                          DropdownMenuItem(
                            value: 'offer',
                            child: Text('Offer'),
                          ),
                          DropdownMenuItem(
                            value: 'never',
                            child: Text('Never offer'),
                          ),
                        ],
                        onChanged: (v) async {
                          if (v == null) return;
                          try {
                            await _b.translateSetLanguage(e.key, v);
                          } on Object {
                            // Reloading shows what Gecko kept.
                          }
                          await _load();
                        },
                      ),
                    ),
                  header('Sites never translated'),
                  if (_sites.isEmpty) const ListTile(title: Text('None')),
                  for (final s in _sites)
                    ListTile(
                      title: Text(
                        Uri.tryParse(s)?.host.isNotEmpty == true
                            ? Uri.parse(s).host
                            : s,
                      ),
                      trailing: IconButton(
                        tooltip: 'Translate this site again',
                        icon: const Icon(Icons.close),
                        onPressed: () async {
                          try {
                            await _b.translateSetNeverSiteFor(s, false);
                          } on Object {
                            // As above.
                          }
                          await _load();
                        },
                      ),
                    ),
                  const SizedBox(height: 24),
                ],
              ],
            ),
    );
  }
}
