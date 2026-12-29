import 'dart:math';

import 'package:flutter/material.dart';

/// A [Scrollbar] on every platform. Flutter adds one by itself on computers
/// only, which this replaces.
class PageScrollbar extends StatelessWidget {
  final ScrollController? controller;
  final Widget child;

  const PageScrollbar({super.key, this.controller, required this.child});

  @override
  Widget build(BuildContext context) => Scrollbar(
        controller: controller,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: child,
        ),
      );
}

/// Free space for the home indicator at the end of a scrolling page.
double bottomPadding(BuildContext context, {double minimum = 24}) =>
    max(MediaQuery.viewPaddingOf(context).bottom, minimum);
