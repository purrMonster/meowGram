import 'package:flutter/material.dart';

/// The meowGram app logo: a cat-head chat bubble on a violet rounded square.
///
/// Rendered from `brand/meowgram-icon.svg` by `brand/render.sh`; the PNG
/// carries its own rounded corners, so it sits on any background.
class MeowGramLogo extends StatelessWidget {
  static const assetPath = 'assets/brand/logo.png';

  final double size;

  const MeowGramLogo({super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      assetPath,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      semanticLabel: 'meowGram',
    );
  }
}
