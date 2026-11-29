// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'auth.dart';
import 'core/vault.dart';
import 'files.dart';

void _snack(BuildContext context, String text) {
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}

String _err(Object e) =>
    e.toString().replaceFirst(RegExp(r'^CoreError\([^)]*\): '), '');

Timer? _clipTimer;

/// Copies a secret and clears the clipboard after 30 seconds.
Future<void> copySecret(BuildContext context, String text, String what) async {
  await Clipboard.setData(ClipboardData(text: text));
  _clipTimer?.cancel();
  _clipTimer = Timer(const Duration(seconds: 30), () async {
    final now = await Clipboard.getData(Clipboard.kTextPlain);
    if (now?.text == text) {
      await Clipboard.setData(const ClipboardData(text: ''));
    }
  });
  if (context.mounted) {
    _snack(context, '$what copied. The clipboard is cleared in 30 seconds.');
  }
}

/// A password field that never asks the keyboard to learn or suggest.
class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.controller,
    required this.label,
    this.autofocus = false,
    this.onSubmitted,
  });
  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<SecretField> {
  bool _show = false;
  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    autofocus: widget.autofocus,
    obscureText: !_show,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: TextInputType.visiblePassword,
    onSubmitted: widget.onSubmitted,
    decoration: InputDecoration(
      labelText: widget.label,
      border: const OutlineInputBorder(),
      suffixIcon: IconButton(
        tooltip: _show ? 'Hide' : 'Show',
        icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
        onPressed: () => setState(() => _show = !_show),
      ),
    ),
  );
}

Future<String?> askPassword(
  BuildContext context,
  String title, {
  String label = 'Password',
  String? hint,
}) async {
  final ctl = TextEditingController();
  final r = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(hint),
            ),
          SecretField(
            controller: ctl,
            label: label,
            autofocus: true,
            onSubmitted: (v) => Navigator.pop(c, v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, ctl.text),
          child: const Text('OK'),
        ),
      ],
    ),
  );
  ctl.dispose();
  return r;
}

/// Unlocks the vault (fingerprint first if set up). Returns true when unlocked.
Future<bool> unlockVault(BuildContext context, VaultService vault) async {
  if (vault.unlocked) return true;
  if (!vault.exists) return false;
  if (await Auth.hasVaultKey()) {
    try {
      final kek = await Auth.unwrapVaultKey();
      if (kek != null) {
        await vault.unlockWithKek(kek);
        return true;
      }
    } on PlatformException catch (e) {
      if (context.mounted) {
        _snack(context, e.message ?? 'Fingerprint unlock failed');
      }
    } on Object {
      // Fall back to the password.
    }
  }
  if (!context.mounted) return false;
  final pw = await askPassword(
    context,
    'Unlock the vault',
    label: 'Master password',
  );
  if (pw == null || pw.isEmpty) return false;
  try {
    await vault.unlock(pw);
    return true;
  } on Object catch (e) {
    if (context.mounted) _snack(context, _err(e));
    return false;
  }
}

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key, required this.vault});
  final VaultService vault;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  VaultService get v => widget.vault;
  String _search = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    Auth.setSecure(true, reason: 'vault');
    v.refresh();
    if (v.exists && !v.unlocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
    }
  }

  @override
  void dispose() {
    Auth.setSecure(false, reason: 'vault');
    super.dispose();
  }

  Future<void> _unlock() async {
    setState(() => _busy = true);
    await unlockVault(context, v);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _create() async {
    final a = TextEditingController(), b = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Create your vault'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Choose a master password. It encrypts your saved logins and cannot be '
              'recovered: if you forget it, the vault is lost. Use a long passphrase.',
            ),
            const SizedBox(height: 12),
            SecretField(
              controller: a,
              label: 'Master password',
              autofocus: true,
            ),
            const SizedBox(height: 8),
            SecretField(controller: b, label: 'Repeat it'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    final pw = a.text, again = b.text;
    a.dispose();
    b.dispose();
    if (ok != true || !mounted) return;
    if (pw != again) return _snack(context, "The passwords didn't match.");
    setState(() => _busy = true);
    try {
      await v.create(pw);
      if (mounted && await Auth.available()) await _offerFingerprint();
    } on Object catch (e) {
      if (mounted) _snack(context, _err(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _offerFingerprint() async {
    try {
      if (await Auth.wrapVaultKey(v.kek())) {
        if (mounted) _snack(context, 'Fingerprint unlock is on.');
      }
    } on Object catch (e) {
      if (mounted) _snack(context, 'Fingerprint setup failed: ${_err(e)}');
    }
  }

  Future<void> _edit([LoginItem? item]) async {
    final full = item == null ? null : v.get(item.id);
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => LoginEditScreen(vault: v, item: full),
      ),
    );
    if (saved == true) setState(() {});
  }

  Future<void> _menu(String m) async {
    switch (m) {
      case 'lock':
        v.lock();
      case 'fingerprint':
        await _offerFingerprint();
      case 'nofingerprint':
        await Auth.forgetVaultKey();
        if (mounted) _snack(context, 'Fingerprint unlock is off.');
      case 'password':
        final old = await askPassword(
          context,
          'Change master password',
          label: 'Current password',
        );
        if (old == null || !mounted) return;
        final now = await askPassword(
          context,
          'Change master password',
          label: 'New password (8+ characters)',
        );
        if (now == null || !mounted) return;
        try {
          await v.changePassword(old, now);
          await Auth.forgetVaultKey();
          if (mounted) {
            _snack(
              context,
              'Master password changed. Set up fingerprint unlock again if you use it.',
            );
          }
        } on Object catch (e) {
          if (mounted) _snack(context, _err(e));
        }
      case 'export':
        final pw = await askPassword(
          context,
          'Encrypted export',
          label: 'Export password (8+ characters)',
          hint: 'The file is encrypted with this password, separately from your vault.',
        );
        if (pw == null || !mounted) return;
        try {
          final hex = await v.exportEncrypted(pw);
          await saveTextFile('bacchus-vault.bchv.txt', hex);
        } on Object catch (e) {
          if (mounted) _snack(context, _err(e));
        }
      case 'import':
        try {
          final text = await openTextFile();
          if (text == null || !mounted) return;
          if (RegExp(r'^[0-9a-fA-F\s]+$').hasMatch(text.trim())) {
            final pw = await askPassword(
              context,
              'Import encrypted export',
              label: 'Export password',
            );
            if (pw == null) return;
            final n = await v.importEncrypted(
              text.replaceAll(RegExp(r'\s'), ''),
              pw,
            );
            if (mounted) _snack(context, 'Imported $n logins.');
          } else {
            final n = v.importCsv(text);
            if (mounted) {
              _snack(
                context,
                'Imported $n logins from CSV. Delete the CSV file now: it is not encrypted.',
              );
            }
          }
        } on Object catch (e) {
          if (mounted) _snack(context, _err(e));
        }
      case 'csv':
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Export unencrypted CSV?'),
            content: const Text(
              'Anyone who gets this file can read all your passwords. Use it only to '
              'move to another password manager, then delete it.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Export'),
              ),
            ],
          ),
        );
        if (ok != true || !mounted) return;
        // Ask for the master password again before handing out plain text.
        final pw = await askPassword(
          context,
          'Confirm',
          label: 'Master password',
        );
        if (pw == null || !mounted) return;
        try {
          await v.unlock(pw);
          await saveTextFile(
            'bacchus-passwords.csv',
            v.exportCsv(),
            mime: 'text/csv',
          );
        } on Object catch (e) {
          if (mounted) _snack(context, _err(e));
        }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: v,
      builder: (context, _) {
        final items = v.unlocked
            ? v.list(search: _search.isEmpty ? null : _search)
            : const <LoginItem>[];
        return Scaffold(
          appBar: AppBar(
            title: const Text('Passwords'),
            actions: [
              if (v.unlocked)
                PopupMenuButton<String>(
                  onSelected: _menu,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'lock', child: Text('Lock now')),
                    PopupMenuItem(
                      value: 'fingerprint',
                      child: Text('Use fingerprint to unlock'),
                    ),
                    PopupMenuItem(
                      value: 'nofingerprint',
                      child: Text('Stop using fingerprint'),
                    ),
                    PopupMenuItem(
                      value: 'password',
                      child: Text('Change master password'),
                    ),
                    PopupMenuItem(
                      value: 'export',
                      child: Text('Export (encrypted)'),
                    ),
                    PopupMenuItem(
                      value: 'import',
                      child: Text('Import (encrypted or CSV)'),
                    ),
                    PopupMenuItem(
                      value: 'csv',
                      child: Text('Export as CSV (unencrypted)'),
                    ),
                  ],
                ),
            ],
          ),
          floatingActionButton: v.unlocked
              ? FloatingActionButton(
                  onPressed: () => _edit(),
                  tooltip: 'Add login',
                  child: const Icon(Icons.add),
                )
              : null,
          body: _busy
              ? const Center(child: CircularProgressIndicator())
              : !v.exists
              ? _Empty(
                  icon: Icons.key_outlined,
                  text:
                      'Keep your passwords encrypted on this device, filled into sites for you. '
                      'Nothing is synced or sent anywhere.',
                  action: FilledButton(
                    onPressed: _create,
                    child: const Text('Create vault'),
                  ),
                )
              : !v.unlocked
              ? _Empty(
                  icon: Icons.lock_outline,
                  text: 'The vault is locked.',
                  action: FilledButton(
                    onPressed: _unlock,
                    child: const Text('Unlock'),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: TextField(
                        decoration: const InputDecoration(
                          hintText: 'Search',
                          prefixIcon: Icon(Icons.search),
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        onChanged: (t) => setState(() => _search = t.trim()),
                      ),
                    ),
                    Expanded(
                      child: items.isEmpty
                          ? const Center(
                              child: Text(
                                'No logins yet. They are offered for saving when you sign in to a site.',
                              ),
                            )
                          : ListView.builder(
                              itemCount: items.length,
                              itemBuilder: (context, i) {
                                final l = items[i];
                                return ListTile(
                                  leading: CircleAvatar(
                                    child: Text(
                                      l.host.isEmpty
                                          ? '?'
                                          : l.host[0].toUpperCase(),
                                    ),
                                  ),
                                  title: Text(l.host),
                                  subtitle: Text(
                                    l.username.isEmpty
                                        ? '(no username)'
                                        : l.username,
                                  ),
                                  onTap: () => _edit(l),
                                  trailing: IconButton(
                                    tooltip: 'Copy password',
                                    icon: const Icon(Icons.copy),
                                    onPressed: () => copySecret(
                                      context,
                                      v.get(l.id).password ?? '',
                                      'Password',
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text, required this.action});
  final IconData icon;
  final String text;
  final Widget action;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          action,
        ],
      ),
    ),
  );
}

class LoginEditScreen extends StatefulWidget {
  const LoginEditScreen({super.key, required this.vault, this.item});
  final VaultService vault;
  final LoginItem? item;

  @override
  State<LoginEditScreen> createState() => _LoginEditScreenState();
}

class _LoginEditScreenState extends State<LoginEditScreen> {
  late final _origin = TextEditingController(
    text: widget.item?.origin ?? 'https://',
  );
  late final _user = TextEditingController(text: widget.item?.username ?? '');
  late final _pass = TextEditingController(text: widget.item?.password ?? '');
  late final _notes = TextEditingController(text: widget.item?.notes ?? '');
  int _length = 20;
  bool _symbols = true;

  @override
  void dispose() {
    for (final c in [_origin, _user, _pass, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final origin = _origin.text.trim();
    if (!RegExp(r'^https?://[^/\s]+').hasMatch(origin) || _pass.text.isEmpty) {
      _snack(context, 'A site address (https://…) and a password are needed.');
      return;
    }
    final it = widget.item;
    if (it == null) {
      widget.vault.add(
        origin: origin,
        username: _user.text,
        password: _pass.text,
        notes: _notes.text,
      );
    } else {
      widget.vault.update(
        it.id,
        origin: origin,
        username: _user.text,
        password: _pass.text,
        notes: _notes.text,
      );
    }
    Navigator.pop(context, true);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this login?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    widget.vault.remove(widget.item!.id);
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    Widget field(
      TextEditingController c,
      String label, {
      TextInputType? type,
    }) => TextField(
      controller: c,
      keyboardType: type,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item == null ? 'New login' : 'Edit login'),
        actions: [
          if (widget.item != null)
            IconButton(
              tooltip: 'Delete',
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
            ),
          IconButton(
            tooltip: 'Save',
            onPressed: _save,
            icon: const Icon(Icons.check),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          field(_origin, 'Site', type: TextInputType.url),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: field(_user, 'Username or email')),
              IconButton(
                tooltip: 'Copy username',
                onPressed: () => copySecret(context, _user.text, 'Username'),
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: SecretField(controller: _pass, label: 'Password'),
              ),
              IconButton(
                tooltip: 'Copy password',
                onPressed: () => copySecret(context, _pass.text, 'Password'),
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Generate a password',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Row(
                    children: [
                      Text('$_length characters'),
                      Expanded(
                        child: Slider(
                          value: _length.toDouble(),
                          min: 12,
                          max: 64,
                          divisions: 52,
                          onChanged: (x) => setState(() => _length = x.round()),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Checkbox(
                        value: _symbols,
                        onChanged: (x) => setState(() => _symbols = x ?? true),
                      ),
                      const Text('Symbols'),
                      const Spacer(),
                      FilledButton.tonal(
                        onPressed: () => setState(
                          () => _pass.text = widget.vault.generate(
                            length: _length,
                            symbols: _symbols,
                          ),
                        ),
                        child: const Text('Generate'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _notes,
            maxLines: 4,
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(
              labelText: 'Notes',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    );
  }
}
