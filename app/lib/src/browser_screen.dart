// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'browser_controller.dart';
import 'popup_chip.dart';
import 'popup_policy.dart';
import 'self_test.dart';
import 'self_test_sheet.dart';
import 'url_input.dart';

class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key, this.controller});

  /// Injected in tests; created on demand otherwise.
  final BrowserController? controller;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  late final BrowserController _browser =
      widget.controller ?? BrowserController();
  final _policy = PopupPolicy();
  final _address = TextEditingController();
  final _addressFocus = FocusNode();

  PopupRequest? _pending;
  int _pendingCount = 0;
  int _silentlyBlocked = 0;
  Timer? _chipTimer;
  late final SelfTestRun _selfTest = SelfTestRun(_browser)
    ..addListener(_onSelfTest);

  @override
  void initState() {
    super.initState();
    _browser.addListener(_onBrowserChanged);
    _browser.onPopup = _onPopup;
  }

  void _onBrowserChanged() {
    if (!_addressFocus.hasFocus) _address.text = _browser.url;
    setState(() {});
  }

  void _onPopup(PopupRequest req) {
    if (_selfTest.running) {
      _selfTest.popupBlocked(req);
      return;
    }
    switch (_policy.ruleFor(req.opener)) {
      case SitePopupRule.allow:
        _browser.openPopup(req.target);
      case SitePopupRule.block:
        setState(() => _silentlyBlocked++);
      case SitePopupRule.ask:
        setState(() {
          _pendingCount = _pending != null && _pending!.opener == req.opener
              ? _pendingCount + 1
              : 1;
          _pending = req;
        });
        // Ignored chips count as Deny.
        _chipTimer?.cancel();
        _chipTimer = Timer(
          const Duration(seconds: 8),
          () => _choose(PopupChoice.deny),
        );
    }
  }

  void _choose(PopupChoice choice) {
    final req = _pending;
    _chipTimer?.cancel();
    if (req == null) return;
    if (_policy.apply(req.opener, choice) && req.target.isNotEmpty) {
      _browser.openPopup(req.target);
    }
    setState(() => _pending = null);
  }

  void _runSelfTest() => _selfTest.start();

  void _onSelfTest() {
    if (!_selfTest.done || !mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SelfTestSheet(
        run: _selfTest,
        onOpen: _browser.load,
        onRerun: _runSelfTest,
      ),
    );
  }

  void _submit(String text) {
    _addressFocus.unfocus();
    _browser.load(resolveInput(text));
  }

  @override
  void dispose() {
    _chipTimer?.cancel();
    _selfTest.dispose();
    _browser.removeListener(_onBrowserChanged);
    if (widget.controller == null) _browser.dispose();
    _address.dispose();
    _addressFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _Toolbar(
              browser: _browser,
              address: _address,
              focus: _addressFocus,
              blockedCount: _silentlyBlocked,
              onSubmit: _submit,
              onSelfTest: kDevBuild ? _runSelfTest : null,
              selfTestRunning: _selfTest.running,
            ),
            if (_browser.loading)
              LinearProgressIndicator(
                value: _browser.progress / 100,
                minHeight: 2,
              ),
            Expanded(
              child: Stack(
                children: [
                  const Positioned.fill(child: _GeckoView()),
                  if (pending != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: PopupChip(
                        openerHost:
                            Uri.tryParse(pending.opener)?.host ??
                            pending.opener,
                        targetHost: Uri.tryParse(pending.target)?.host ?? '',
                        count: _pendingCount,
                        onChoice: _choose,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.browser,
    required this.address,
    required this.focus,
    required this.blockedCount,
    required this.onSubmit,
    this.onSelfTest,
    this.selfTestRunning = false,
  });

  final BrowserController browser;
  final TextEditingController address;
  final FocusNode focus;
  final int blockedCount;
  final ValueChanged<String> onSubmit;

  /// Dev builds only.
  final VoidCallback? onSelfTest;
  final bool selfTestRunning;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: browser.canGoBack ? browser.back : null,
            icon: const Icon(Icons.arrow_back),
          ),
          Expanded(
            child: TextField(
              controller: address,
              focusNode: focus,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              autocorrect: false,
              enableSuggestions: false,
              // Ask system keyboards not to learn what is typed here.
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(
                hintText: 'Search Startpage or type an address',
                isDense: true,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                prefixIcon: Badge(
                  isLabelVisible: blockedCount > 0,
                  label: Text('$blockedCount'),
                  child: const Icon(Icons.shield_outlined, size: 20),
                ),
              ),
              onSubmitted: onSubmit,
            ),
          ),
          if (onSelfTest != null)
            IconButton(
              tooltip: 'Run privacy self-test',
              onPressed: selfTestRunning ? null : onSelfTest,
              icon: selfTestRunning
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.science_outlined),
            ),
          IconButton(
            tooltip: browser.loading ? 'Stop' : 'Reload',
            onPressed: browser.loading ? browser.stop : browser.reload,
            icon: Icon(browser.loading ? Icons.close : Icons.refresh),
          ),
        ],
      ),
    );
  }
}

/// GeckoView embedded with hybrid composition, which handles SurfaceView-based
/// views and the keyboard best. Measuring its performance is the M0 spike.
class _GeckoView extends StatelessWidget {
  const _GeckoView();

  static const _viewType = 'bacchus/geckoview';

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return const Center(child: Text('Bacchus runs on Android only.'));
    }
    return PlatformViewLink(
      viewType: _viewType,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) =>
          PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: _viewType,
              layoutDirection: TextDirection.ltr,
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () => params.onFocusChanged(true),
            )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..create(),
    );
  }
}
