// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A popup or new-tab request the engine blocked and reported to us.
class PopupRequest {
  PopupRequest(this.opener, this.target);
  final String opener;
  final String target;
}

/// Dart side of the `bacchus/browser` channel (see BrowserChannel.kt).
class BrowserController extends ChangeNotifier {
  BrowserController({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('bacchus/browser') {
    _channel.setMethodCallHandler(_onEvent);
  }

  final MethodChannel _channel;

  String url = '';
  String title = '';
  int progress = 0;
  bool loading = false;
  bool canGoBack = false;
  bool canGoForward = false;

  /// Called for every popup the engine blocked.
  void Function(PopupRequest request)? onPopup;

  /// Raw report from the dev self-test page (JSON).
  void Function(String json)? onSelfTestReport;

  /// Every engine event, for the self-test debug log.
  void Function(String event, Object? arg)? onEvent;

  Future<void> load(String url) => _channel.invokeMethod('load', {'url': url});
  Future<void> openPopup(String url) =>
      _channel.invokeMethod('openPopup', {'url': url});
  Future<void> back() => _channel.invokeMethod('back');
  Future<void> forward() => _channel.invokeMethod('forward');
  Future<void> reload() => _channel.invokeMethod('reload');
  Future<void> stop() => _channel.invokeMethod('stop');

  Future<Map<String, Object?>> deviceInfo() async {
    final m = await _channel.invokeMethod<Map>('deviceInfo');
    return Map<String, Object?>.from(m ?? const {});
  }

  Future<void> _onEvent(MethodCall call) async {
    if (call.method != 'onSelfTestReport') {
      onEvent?.call(call.method, call.arguments);
    }
    switch (call.method) {
      case 'onSelfTestReport':
        onSelfTestReport?.call(call.arguments as String);
        return;
      case 'onAlert':
        return;
      case 'onPageStart':
        url = call.arguments as String;
        loading = true;
      case 'onPageStop':
        loading = false;
      case 'onProgress':
        progress = call.arguments as int;
      case 'onCanGoBack':
        canGoBack = call.arguments as bool;
      case 'onCanGoForward':
        canGoForward = call.arguments as bool;
      case 'onTitle':
        title = call.arguments as String;
      case 'onPopupBlocked':
        final m = Map<String, dynamic>.from(call.arguments as Map);
        onPopup?.call(
          PopupRequest(m['opener'] as String, m['target'] as String),
        );
        return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}
