import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Corner radii: fields, buttons and rows use [control], pictures and panels
/// [panel], message bubbles [bubble]. Only avatars and the message box are
/// fully round.
abstract final class Corners {
  static const double control = 12;
  static const double panel = 16;
  static const double bubble = 18;
}

/// Colours that Material's [ColorScheme] has no role for.
@immutable
class ChatColors extends ThemeExtension<ChatColors> {
  /// The bar at the top. Dark in both modes: on an iPhone's Home Screen app
  /// the clock and battery are always drawn in white over it.
  final Color header;
  final Color onHeader;

  /// Secondary text in the bar.
  final Color onHeaderMuted;
  final Color ownBubble;
  final Color onOwnBubble;
  final Color ownBubbleMuted;
  final Color peerBubble;

  /// Someone is connected.
  final Color online;

  const ChatColors({
    required this.header,
    required this.onHeader,
    required this.onHeaderMuted,
    required this.ownBubble,
    required this.onOwnBubble,
    required this.ownBubbleMuted,
    required this.peerBubble,
    required this.online,
  });

  static const light = ChatColors(
    header: Color(0xFF46328F),
    onHeader: Color(0xFFFBFAFE),
    onHeaderMuted: Color(0xFFD3CAF2),
    ownBubble: Color(0xFF5A41B5),
    onOwnBubble: Color(0xFFFBFAFE),
    ownBubbleMuted: Color(0xFFD9D0F7),
    peerBubble: Color(0xFFEDEAF5),
    online: Color(0xFF1E7A4B),
  );

  static const dark = ChatColors(
    header: Color(0xFF221B3D),
    onHeader: Color(0xFFEDE9F6),
    onHeaderMuted: Color(0xFFB9AFD8),
    ownBubble: Color(0xFF4C3A9C),
    onOwnBubble: Color(0xFFF1EDFC),
    ownBubbleMuted: Color(0xFFCBC0F2),
    peerBubble: Color(0xFF292536),
    online: Color(0xFF6BCB98),
  );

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
  static const String fontFamily = 'PlusJakartaSans';

  /// Digits of equal width, for times and counts.
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  static final ThemeData light = _build(
    const ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF5A41B5),
      onPrimary: Color(0xFFFBFAFE),
      primaryContainer: Color(0xFFE6DFFB),
      onPrimaryContainer: Color(0xFF2E1D73),
      secondary: Color(0xFF5D5677),
      onSecondary: Color(0xFFFBFAFE),
      secondaryContainer: Color(0xFFE6DFFB),
      onSecondaryContainer: Color(0xFF2E1D73),
      error: Color(0xFFB3261E),
      onError: Color(0xFFFFF8F7),
      errorContainer: Color(0xFFFBE0DD),
      onErrorContainer: Color(0xFF6B120C),
      surface: Color(0xFFFCFBFE),
      onSurface: Color(0xFF1C1926),
      onSurfaceVariant: Color(0xFF585369),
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
      primary: Color(0xFFCABDFF),
      onPrimary: Color(0xFF2B1A70),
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
      surface: Color(0xFF14121B),
      onSurface: Color(0xFFEAE6F2),
      onSurfaceVariant: Color(0xFFBAB3CA),
      surfaceContainerLowest: Color(0xFF0F0D15),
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
    final text = TextTheme(
      displayLarge: style(40, bold, 1.15),
      displayMedium: style(36, bold, 1.15),
      displaySmall: style(32, bold, 1.2),
      headlineLarge: style(30, bold, 1.2),
      headlineMedium: style(28, bold, 1.2),
      headlineSmall: style(23, bold, 1.25),
      titleLarge: style(18, bold, 1.3),
      titleMedium: style(17, semibold, 1.3),
      titleSmall: style(15, semibold, 1.35),
      bodyLarge: style(16, regular, 1.4),
      bodyMedium: style(15, regular, 1.45),
      bodySmall: style(13, regular, 1.4),
      labelLarge: style(15, semibold, 1.3),
      labelMedium: style(13, medium, 1.3),
      labelSmall: style(12, medium, 1.3),
    ).apply(bodyColor: colors.onSurface, displayColor: colors.onSurface);

    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(Corners.control),
    );
    const buttonSize = Size(48, 48);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 20, vertical: 12);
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
        backgroundColor: chat.header,
        foregroundColor: chat.onHeader,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: 8,
        titleTextStyle: text.titleLarge!.copyWith(color: chat.onHeader),
        systemOverlayStyle: SystemUiOverlayStyle.light,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: buttonSize,
          padding: buttonPadding,
          shape: shape,
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: buttonSize,
          padding: buttonPadding,
          shape: shape,
          side: BorderSide(color: colors.outline),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: buttonSize,
          shape: shape,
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
        backgroundColor: colors.surfaceContainerLow,
        labelStyle: text.labelLarge!.copyWith(fontWeight: medium),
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
      drawerTheme: DrawerThemeData(
        width: 320,
        backgroundColor: colors.surfaceContainerLow,
        shape: const RoundedRectangleBorder(),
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
            .copyWith(fontWeight: bold, height: 1, fontFeatures: tabular),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineVariant,
        space: 1,
        thickness: 1,
      ),
    );
  }
}

/// [duration], or none for people who asked their device for less motion.
Duration motion(BuildContext context, Duration duration) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
