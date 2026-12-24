import 'dart:math';

import 'package:flutter/widgets.dart';

/// Adds [insets] to what [SafeArea] and app bars keep free. Rebuilt with every
/// change of the window, which includes turning the device.
class InsetMediaQuery extends StatelessWidget {
  final EdgeInsets Function() insets;
  final Widget child;

  const InsetMediaQuery({super.key, required this.insets, required this.child});

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final device = insets();
    if (device == EdgeInsets.zero) return child;
    EdgeInsets larger(EdgeInsets a, EdgeInsets b) => EdgeInsets.fromLTRB(
          max(a.left, b.left),
          max(a.top, b.top),
          max(a.right, b.right),
          max(a.bottom, b.bottom),
        );
    // An open keyboard covers the home indicator.
    final keyboard = data.viewInsets.bottom > 0;
    return MediaQuery(
      data: data.copyWith(
        viewPadding: larger(data.viewPadding, device),
        padding: larger(
          data.padding,
          keyboard ? device.copyWith(bottom: 0) : device,
        ),
      ),
      child: child,
    );
  }
}
