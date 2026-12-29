import 'package:flutter/material.dart';

/// Corner radii: fields use [control], cards and pictures [panel], message
/// bubbles [bubble]. Bars and buttons that float are fully round.
abstract final class Corners {
  static const double control = 16;
  static const double panel = 20;
  static const double bubble = 20;

  /// The corner a run of messages ends on, on its sender's side.
  static const double tail = 5;
}

/// Colours that Material's [ColorScheme] has no role for.
@immutable
class ChatColors extends ThemeExtension<ChatColors> {
  /// Bars that float over what scrolls behind them.
  final Color glass;
  final Color glassEdge;
  final Color shadow;

  /// Grouped rows, over the coloured light.
  final Color card;
  final Color line;
  final Color ownBubble;
  final Color onOwnBubble;

  /// The inside of the ears on bubbles.
  final Color innerEar;
  final Color lounge;
  final Color onLounge;
  final Color onLoungeMuted;

  /// How strong the light is at most, in the top and bottom corners.
  final (double, double) lightAlpha;

  const ChatColors({
    required this.glass,
    required this.glassEdge,
    required this.shadow,
    required this.card,
    required this.line,
    required this.ownBubble,
    required this.onOwnBubble,
    required this.innerEar,
    required this.lounge,
    required this.onLounge,
    required this.onLoungeMuted,
    required this.lightAlpha,
  });

  static const light = ChatColors(
    glass: Color(0xA8FFFFFF),
    glassEdge: Color(0xE6FFFFFF),
    shadow: Color(0x29322360),
    card: Color(0xBDFFFFFF),
    line: Color(0x1F3C2D64),
    ownBubble: Color(0xFF5A41B5),
    onOwnBubble: Color(0xFFFFFFFF),
    innerEar: Color(0xFFF7B2D0),
    lounge: Color(0xFF5A41B5),
    onLounge: Color(0xFFFFFFFF),
    onLoungeMuted: Color(0xFFEBE6FC),
    lightAlpha: (0.31, 0.27),
  );

  static const dark = ChatColors(
    glass: Color(0x9E221D30),
    glassEdge: Color(0x24FFFFFF),
    shadow: Color(0x73000000),
    card: Color(0x12FFFFFF),
    line: Color(0x1AFFFFFF),
    ownBubble: Color(0xFF6650C4),
    onOwnBubble: Color(0xFFFFFFFF),
    innerEar: Color(0xFFD98DB0),
    lounge: Color(0xFF4C3A9C),
    onLounge: Color(0xFFFFFFFF),
    onLoungeMuted: Color(0xFFEBE6FC),
    lightAlpha: (0.42, 0.34),
  );

  /// [glow] as it falls on the page: as strong as [lightAlpha] allows while
  /// text on it, and on a [card] over it, stays readable. Yellow reaches that
  /// point long before blue does.
  (Color, Color) lit(ColorScheme colors, (Color, Color) glow) {
    Color dim(Color color, double most) {
      for (var alpha = most; alpha > 0; alpha -= 0.01) {
        final light = color.withValues(alpha: alpha);
        final page = Color.alphaBlend(light, colors.surface);
        final readable = [
          for (final back in [page, Color.alphaBlend(card, page)])
            for (final text in [
              colors.onSurfaceVariant,
              colors.primary,
              colors.error,
            ])
              contrast(text, back) >= 4.5,
        ].every((ok) => ok);
        if (readable) return light;
      }
      return color.withValues(alpha: 0);
    }

    return (dim(glow.$1, lightAlpha.$1), dim(glow.$2, lightAlpha.$2));
  }

  static ChatColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<ChatColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  ChatColors copyWith() => this;

  @override
  ChatColors lerp(ChatColors? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The look of the whole app; screens take colours, sizes and shapes from here.
abstract final class AppTheme {
  static const String fontFamily = 'Figtree';

  /// For the few big titles.
  static const String displayFamily = 'Gabarito';

  /// Digits of equal width, for times and counts.
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  static final ThemeData light = _build(
    const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF5A41B5),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFE6DFFB),
      onPrimaryContainer: Color(0xFF2E1D73),
      secondary: Color(0xFF5D5677),
      onSecondary: Color(0xFFFBFAFE),
      secondaryContainer: Color(0xFFE6DFFB),
      onSecondaryContainer: Color(0xFF2E1D73),
      error: Color(0xFFA8201A),
      onError: Color(0xFFFFF8F7),
      errorContainer: Color(0xFFFBE0DD),
      onErrorContainer: Color(0xFF6B120C),
      surface: Color(0xFFFBFAFE),
      onSurface: Color(0xFF1E1830),
      onSurfaceVariant: Color(0xFF5C5570),
      surfaceContainerLowest: Color(0xFFFEFDFF),
      surfaceContainerLow: Color(0xFFF6F4FB),
      surfaceContainer: Color(0xFFF1EEF8),
      surfaceContainerHigh: Color(0xFFEBE7F4),
      surfaceContainerHighest: Color(0xFFE4DFEF),
      outline: Color(0xFF7B758C),
      outlineVariant: Color(0xFFD8D2E4),
      inverseSurface: Color(0xFF312D3E),
      onInverseSurface: Color(0xFFF4F1FA),
      inversePrimary: Color(0xFFCABDFF),
      shadow: Color(0xFF1C1926),
      scrim: Color(0xFF0E0C15),
      surfaceTint: Colors.transparent,
    ),
    ChatColors.light,
  );

  static final ThemeData dark = _build(
    const ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFFB7A6FA),
      onPrimary: Color(0xFF17131F),
      primaryContainer: Color(0xFF41318A),
      onPrimaryContainer: Color(0xFFE9E2FF),
      secondary: Color(0xFFC9C1DC),
      onSecondary: Color(0xFF312B42),
      secondaryContainer: Color(0xFF41318A),
      onSecondaryContainer: Color(0xFFE9E2FF),
      error: Color(0xFFFFB4AB),
      onError: Color(0xFF61110B),
      errorContainer: Color(0xFF7A211A),
      onErrorContainer: Color(0xFFFFE0DC),
      surface: Color(0xFF0E0B16),
      onSurface: Color(0xFFF4F1FA),
      onSurfaceVariant: Color(0xFFB8B0CA),
      surfaceContainerLowest: Color(0xFF0A0810),
      surfaceContainerLow: Color(0xFF1A1723),
      surfaceContainer: Color(0xFF201D2A),
      surfaceContainerHigh: Color(0xFF292536),
      surfaceContainerHighest: Color(0xFF332F41),
      outline: Color(0xFF948DA6),
      outlineVariant: Color(0xFF3F3A4E),
      inverseSurface: Color(0xFFE6E1F0),
      onInverseSurface: Color(0xFF2B2737),
      inversePrimary: Color(0xFF5A41B5),
      shadow: Color(0xFF07060B),
      scrim: Color(0xFF07060B),
      surfaceTint: Colors.transparent,
    ),
    ChatColors.dark,
  );

  static ThemeData _build(ColorScheme colors, ChatColors chat) {
    TextStyle style(double size, FontWeight weight, double height) => TextStyle(
          fontFamily: fontFamily,
          fontSize: size,
          fontWeight: weight,
          height: height,
          letterSpacing: 0,
        );
    const regular = FontWeight.w400;
    const medium = FontWeight.w500;
    const semibold = FontWeight.w600;
    const bold = FontWeight.w700;
    TextStyle display(double size) =>
        style(size, bold, 1.15).copyWith(fontFamily: displayFamily);
    final text = TextTheme(
      displayLarge: display(44),
      displayMedium: display(40),
      displaySmall: display(36),
      headlineLarge: display(34),
      headlineMedium: display(28),
      headlineSmall: display(24),
      titleLarge: style(20, bold, 1.25),
      titleMedium: style(18, bold, 1.22),
      titleSmall: style(15, semibold, 1.35),
      bodyLarge: style(17, regular, 22 / 17),
      bodyMedium: style(16, regular, 1.38),
      bodySmall: style(14, regular, 1.3),
      labelLarge: style(17, semibold, 1.25),
      labelMedium: style(13, medium, 1.3),
      labelSmall: style(13, regular, 1.3),
    ).apply(bodyColor: colors.onSurface, displayColor: colors.onSurface);

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(Corners.control),
    );
    const round = StadiumBorder();
    const buttonSize = Size(48, 48);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 22, vertical: 12);
    OutlineInputBorder field(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(Corners.control),
          borderSide: BorderSide(color: color, width: width),
        );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      fontFamily: fontFamily,
      textTheme: text,
      scaffoldBackgroundColor: colors.surface,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      extensions: [chat],
      appBarTheme: AppBarTheme(
        toolbarHeight: 60,
        backgroundColor: Colors.transparent,
        foregroundColor: colors.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: 8,
        titleTextStyle: text.titleLarge,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colors.primary,
        selectionColor: colors.primary.withValues(alpha: 0.32),
        selectionHandleColor: colors.primary,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: buttonSize,
          padding: buttonPadding,
          shape: round,
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: buttonSize,
          padding: buttonPadding,
          shape: round,
          side: BorderSide(color: colors.outline),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: buttonSize,
          shape: round,
          textStyle: text.labelLarge,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: buttonSize, iconSize: 24),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: field(colors.outline),
        enabledBorder: field(colors.outline),
        focusedBorder: field(colors.primary, 2),
        errorBorder: field(colors.error),
        focusedErrorBorder: field(colors.error, 2),
        labelStyle: text.bodyLarge!.copyWith(color: colors.onSurfaceVariant),
        hintStyle: text.bodyLarge!.copyWith(color: colors.onSurfaceVariant),
        helperStyle: text.bodySmall!.copyWith(color: colors.onSurfaceVariant),
        errorStyle: text.bodySmall!.copyWith(color: colors.error),
        helperMaxLines: 3,
        errorMaxLines: 3,
        contentPadding: const EdgeInsets.all(16),
      ),
      listTileTheme: ListTileThemeData(
        minTileHeight: 56,
        titleTextStyle: text.bodyLarge!.copyWith(fontWeight: medium),
        subtitleTextStyle:
            text.bodySmall!.copyWith(color: colors.onSurfaceVariant),
        iconColor: colors.onSurfaceVariant,
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Corners.control),
        ),
        side: BorderSide(color: colors.outlineVariant),
        backgroundColor: chat.card,
        labelStyle: text.bodyMedium!.copyWith(fontWeight: medium),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Corners.panel),
        ),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyMedium,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(Corners.panel)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: shape,
        contentTextStyle:
            text.bodyMedium!.copyWith(color: colors.onInverseSurface),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        textStyle: text.labelSmall!.copyWith(color: colors.onInverseSurface),
        decoration: BoxDecoration(
          color: colors.inverseSurface,
          borderRadius: BorderRadius.circular(8),
        ),
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: colors.primary,
        textColor: colors.onPrimary,
        textStyle: text.labelSmall!
            .copyWith(fontSize: 14, fontWeight: bold, height: 1),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
  }
}

/// The contrast ratio of two opaque colours, from 1 to 21.
double contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
  return x > y ? x / y : y / x;
}

/// [duration], or none for people who asked their device for less motion.
Duration motion(BuildContext context, Duration duration) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
