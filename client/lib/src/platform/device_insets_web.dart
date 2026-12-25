import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

web.HTMLElement? _probe;

/// The parts of the page under the notch, clock and home indicator. Flutter
/// reports none in browsers, but an app on an iPhone's Home Screen has them.
EdgeInsets deviceInsets() {
  final probe = _probe ??= _createProbe();
  final style = web.window.getComputedStyle(probe);
  double side(String value) =>
      double.tryParse(value.replaceAll('px', '')) ?? 0;
  return EdgeInsets.fromLTRB(
    side(style.paddingLeft),
    side(style.paddingTop),
    side(style.paddingRight),
    side(style.paddingBottom),
  );
}

web.HTMLElement _createProbe() {
  final probe = web.document.createElement('div') as web.HTMLElement
    ..id = 'device-insets';
  probe.setAttribute('aria-hidden', 'true');
  probe.style
    ..position = 'fixed'
    ..visibility = 'hidden'
    ..pointerEvents = 'none'
    ..paddingTop = 'env(safe-area-inset-top)'
    ..paddingRight = 'env(safe-area-inset-right)'
    ..paddingBottom = 'env(safe-area-inset-bottom)'
    ..paddingLeft = 'env(safe-area-inset-left)';
  web.document.body!.append(probe);
  return probe;
}
