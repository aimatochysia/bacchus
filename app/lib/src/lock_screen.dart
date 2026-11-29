// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_lock.dart';
import 'auth.dart';

/// Digit pad drawn by the app, so no system keyboard sees the PIN.
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.onSubmit,
    this.minLength = 4,
    this.maxLength = 12,
  });
  final Future<bool> Function(String pin) onSubmit;
  final int minLength;
  final int maxLength;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  final List<int> _digits = [];
  bool _busy = false;
  bool _wrong = false;

  void _press(int d) {
    if (_busy || _digits.length >= widget.maxLength) return;
    setState(() {
      _wrong = false;
      _digits.add(d);
    });
  }

  void _back() {
    if (_busy || _digits.isEmpty) return;
    setState(() => _digits.removeLast());
  }

  Future<void> _ok() async {
    if (_busy || _digits.length < widget.minLength) return;
    setState(() => _busy = true);
    final pin = _digits.join();
    final ok = await widget.onSubmit(pin);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _digits.clear();
      _wrong = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget key(Widget child, VoidCallback? onTap, {String? label}) => Padding(
      padding: const EdgeInsets.all(6),
      child: SizedBox.square(
        dimension: 72,
        child: Semantics(
          label: label,
          button: true,
          child: Material(
            color: scheme.surfaceContainerHighest,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
    Widget digit(int d) => key(
      Text('$d', style: Theme.of(context).textTheme.headlineSmall),
      () => _press(d),
      label: '$d',
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 28,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < _digits.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: Icon(
                    Icons.circle,
                    size: 14,
                    color: _wrong ? scheme.error : scheme.primary,
                  ),
                ),
              if (_digits.isEmpty)
                Text(
                  _wrong ? 'Wrong PIN' : ' ',
                  style: TextStyle(color: scheme.error),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        for (final row in const [
          [1, 2, 3],
          [4, 5, 6],
          [7, 8, 9],
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [for (final d in row) digit(d)],
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            key(const Icon(Icons.backspace_outlined), _back, label: 'Delete'),
            digit(0),
            key(
              _busy
                  ? const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check),
              _ok,
              label: 'OK',
            ),
          ],
        ),
      ],
    );
  }
}

/// Covers the whole app until the PIN or a fingerprint unlocks it.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.lock});
  final AppLock lock;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  bool _bio = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    Auth.setSecure(true, reason: 'lock');
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.lock.waitLeft != null && mounted) setState(() {});
    });
    if (widget.lock.useFingerprint) {
      Auth.available().then((a) {
        if (!mounted) return;
        setState(() => _bio = a);
        if (a) _fingerprint();
      });
    }
  }

  Future<void> _fingerprint() async {
    try {
      if (await Auth.authenticate('Unlock Bacchus')) widget.lock.unlock();
    } on Object {
      // Fall back to the PIN.
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    Auth.setSecure(false, reason: 'lock');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wait = widget.lock.waitLeft;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  'assets/icon/bacchus.png',
                  width: 64,
                  height: 64,
                  filterQuality: FilterQuality.none,
                ),
                const SizedBox(height: 12),
                Text(
                  'Bacchus is locked',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  wait != null
                      ? 'Too many tries. Wait ${wait.inSeconds + 1} s.'
                      : 'Enter your PIN',
                ),
                const SizedBox(height: 16),
                PinPad(onSubmit: widget.lock.tryPin),
                if (_bio)
                  TextButton.icon(
                    onPressed: _fingerprint,
                    icon: const Icon(Icons.fingerprint),
                    label: const Text('Use fingerprint'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Choosing a PIN: enter it twice.
class SetPinScreen extends StatefulWidget {
  const SetPinScreen({super.key, required this.lock, this.firstRun = false});
  final AppLock lock;
  final bool firstRun;

  @override
  State<SetPinScreen> createState() => _SetPinScreenState();
}

class _SetPinScreenState extends State<SetPinScreen> {
  String? _first;
  String? _error;

  Future<bool> _submit(String pin) async {
    if (_first == null) {
      setState(() {
        _first = pin;
        _error = null;
      });
      return true;
    }
    if (pin != _first) {
      setState(() {
        _first = null;
        _error = "The PINs didn't match. Start again.";
      });
      return false;
    }
    await widget.lock.setPin(pin);
    if (mounted && !widget.firstRun) Navigator.of(context).pop();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.firstRun ? null : AppBar(title: const Text('App PIN')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.firstRun) ...[
                  Text(
                    'Lock Bacchus',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Choose a PIN (4 to 12 digits) to open Bacchus. You can also use your '
                    'fingerprint, and turn the lock off in Settings.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                ],
                Text(_first == null ? 'Enter a new PIN' : 'Enter it again'),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const SizedBox(height: 12),
                PinPad(key: ValueKey(_first == null), onSubmit: _submit),
                if (widget.firstRun)
                  TextButton(
                    onPressed: widget.lock.turnOff,
                    child: const Text('Not now (no app lock)'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
