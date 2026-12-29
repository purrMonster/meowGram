import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Flutter 3.44 replaces the page's viewport tag with one that has no
// viewport-fit=cover. In the iPhone Home Screen app that left taps landing
// below the finger, so web/index.html puts the descriptor back. These checks
// keep that script in place until the client moves to Flutter 3.50, which
// keeps viewport-fit itself.
void main() {
  final html = File('web/index.html').readAsStringSync();

  test('the page declares viewport-fit=cover', () {
    final tag = RegExp(r'<meta name="viewport" content="([^"]*)"')
        .firstMatch(html);
    expect(tag, isNotNull);
    expect(tag!.group(1), contains('viewport-fit=cover'));
  });

  test('viewport-fit is kept before Flutter starts', () {
    final keep = html.indexOf('<script id="keep-viewport-fit">');
    final flutter = html.indexOf('flutter_bootstrap.js');
    expect(keep, isNonNegative, reason: 'keep-viewport-fit script is missing');
    expect(flutter, isNonNegative);
    expect(keep, lessThan(flutter),
        reason: 'the observer must be watching before Flutter swaps the tag');
    expect(html.substring(keep, flutter), contains('MutationObserver'));
  });
}
