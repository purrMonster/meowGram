import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/theme/cats.dart';

/// A bar or button that floats over what scrolls behind it. Solid for people
/// who asked their device for more contrast. Never used for messages.
class GlassPanel extends StatelessWidget {
  final double radius;

  /// Off inside an app bar, which would cut the shadow off.
  final bool hasShadow;
  final Widget child;

  const GlassPanel({
    super.key,
    required this.radius,
    this.hasShadow = true,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final chat = ChatColors.of(context);
    final solid = MediaQuery.highContrastOf(context);
    final corners = BorderRadius.circular(radius);
    final content = DecoratedBox(
      decoration: BoxDecoration(
        color: solid ? Theme.of(context).colorScheme.surface : chat.glass,
        borderRadius: corners,
        border: Border.all(
          color: solid ? Theme.of(context).colorScheme.outline : chat.glassEdge,
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
    return CustomPaint(
      painter: hasShadow ? _ShadowPainter(chat.shadow, radius) : null,
      child: ClipRRect(
        borderRadius: corners,
        child: solid
            ? content
            : BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: content,
              ),
      ),
    );
  }
}

/// A shadow around a panel but not behind it, where it would show through.
class _ShadowPainter extends CustomPainter {
  final Color color;
  final double radius;

  const _ShadowPainter(this.color, this.radius);

  @override
  void paint(Canvas canvas, Size size) {
    final panel =
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(panel.outerRect.inflate(48))
          ..addRRect(panel),
      )
      ..drawRRect(
        panel.shift(const Offset(0, 6)),
        Paint()
          ..color = color
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 11),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_ShadowPainter old) =>
      old.color != color || old.radius != radius;
}

/// Dark clock and icons on a light page, and the other way round. On the web
/// the colour is what the browser gives its own bar.
SystemUiOverlayStyle _systemBars(ThemeData theme) {
  final dark = theme.brightness == Brightness.dark;
  final surface = theme.colorScheme.surface;
  return (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
      .copyWith(
    statusBarColor: kIsWeb ? surface : Colors.transparent,
    systemNavigationBarColor: surface,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
  );
}

/// The page colour with soft light in two corners, behind a whole screen.
class AmbientLight extends StatelessWidget {
  final (Color, Color) colors;
  final Widget child;

  const AmbientLight({
    super.key,
    this.colors = ChatLight.home,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chat = ChatColors.of(context);
    final surface = theme.colorScheme.surface;
    final (top, bottom) = chat.lit(theme.colorScheme, colors);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // A screen without an app bar has to say how the clock is drawn.
      value: _systemBars(theme),
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              painter: _LightPainter(surface, top, bottom),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _LightPainter extends CustomPainter {
  final Color surface;
  final Color top;
  final Color bottom;

  const _LightPainter(this.surface, this.top, this.bottom);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final all = Offset.zero & size;
    canvas.drawRect(all, Paint()..color = surface);
    final reach = max(size.width, size.height) * 0.62 / size.shortestSide;
    for (final (color, at) in [
      (top, const Alignment(-0.9, -0.88)),
      (bottom, const Alignment(1, 0.76)),
    ]) {
      canvas.drawRect(
        all,
        Paint()
          ..shader = RadialGradient(
            center: at,
            radius: reach,
            colors: [color, color.withValues(alpha: 0)],
          ).createShader(all),
      );
    }
  }

  @override
  bool shouldRepaint(_LightPainter old) =>
      old.surface != surface || old.top != top || old.bottom != bottom;
}

/// Lets what scrolls to the top edge fade out behind the clock.
class TopFade extends StatelessWidget {
  const TopFade({super.key});

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    // The device's own inset; inside a Scaffold, padding includes the bars.
    final clock = MediaQuery.viewPaddingOf(context).top;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: clock + 24,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [surface, surface.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );
  }
}

/// Home Screen apps added to an iPhone before 3.3 keep drawing a white
/// clock over the page. This puts violet behind it where the page is light.
/// Apps added since then have their own bar, and no inset at the top.
class ClockStrip extends StatelessWidget {
  final bool isWeb;
  final Widget child;

  const ClockStrip({super.key, this.isWeb = kIsWeb, required this.child});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final top = MediaQuery.viewPaddingOf(context).top;
    if (!isWeb || top == 0 || theme.brightness == Brightness.dark) return child;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: top,
          child: IgnorePointer(
            child: ColoredBox(color: theme.colorScheme.primary),
          ),
        ),
      ],
    );
  }
}

/// A round glass button in an app bar, such as Back.
class GlassButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  const GlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => GlassPanel(
        radius: 24,
        hasShadow: false,
        child: IconButton(
          icon: Icon(icon),
          tooltip: tooltip,
          color: Theme.of(context).colorScheme.primary,
          onPressed: onPressed,
        ),
      );
}

/// A screen opened from another one: lit from behind, a round button to go
/// back, and content that scrolls under both.
class LitPage extends StatelessWidget {
  final String? title;
  final (Color, Color) light;
  final bool isDialog;
  final List<Widget> actions;

  /// Its scroll view adds [MediaQuery]'s padding, as [ListView] does by itself.
  final Widget body;

  const LitPage({
    super.key,
    this.title,
    this.light = ChatLight.home,
    this.isDialog = false,
    this.actions = const [],
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return AmbientLight(
      colors: light,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          systemOverlayStyle: _systemBars(Theme.of(context)),
          leadingWidth: 68,
          leading: Center(
            child: GlassButton(
              icon: isDialog
                  ? Icons.close_rounded
                  : Icons.arrow_back_ios_new_rounded,
              tooltip: isDialog ? 'Close' : 'Back',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
          title: title == null
              ? null
              : Text(title!, overflow: TextOverflow.ellipsis),
          actions: actions,
        ),
        body: body,
      ),
    );
  }
}

/// Rows that belong together, on one rounded card with lines between them.
class GroupedCard extends StatelessWidget {
  final List<Widget> children;

  const GroupedCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final chat = ChatColors.of(context);
    return Material(
      color: chat.card,
      borderRadius: BorderRadius.circular(Corners.panel),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) Divider(color: chat.line, indent: 16),
            child,
          ],
        ],
      ),
    );
  }
}
