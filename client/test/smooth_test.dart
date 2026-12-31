// What keeps the app smooth in a phone's browser, where every frame draws the
// whole page again.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/chat_input_bar.dart';
import 'package:meowgram_client/src/widgets/glass.dart';

class _CountingPainter extends CustomPainter {
  final Color color;
  final List<Size> painted;

  const _CountingPainter(this.color, this.painted);

  @override
  void paint(Canvas canvas, Size size) {
    painted.add(size);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).inflate(10),
        const Radius.circular(12),
      ),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          size.bottomRight(Offset.zero),
          [color, color.withValues(alpha: 0.2)],
        ),
    );
  }

  @override
  bool shouldRepaint(_CountingPainter old) => old.color != color;
}

void main() {
  testWidgets('a waiting cursor doesn’t redraw the page all the time',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(body: ChatInputBar(onSendMessage: (_) {})),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    var frames = 0;
    for (var i = 0; i < 60; i++) {
      if (SchedulerBinding.instance.hasScheduledFrame) frames++;
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(frames, lessThan(5));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('without a blur, the glass is nearly solid', (tester) async {
    Future<double> opacity({bool? isBlurred}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: GlassPanel(
            radius: 20,
            isBlurred: isBlurred,
            child: const SizedBox.square(dimension: 60),
          ),
        ),
      );
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(GlassPanel),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return (box.decoration as BoxDecoration).color!.a;
    }

    expect(await opacity(), lessThan(0.7));
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(await opacity(isBlurred: false), greaterThan(0.9));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  group('StillPaint', () {
    final painted = <Size>[];
    setUp(painted.clear);

    Future<void> show(
      WidgetTester tester, {
      Color color = Colors.purple,
      double side = 60,
      bool isWeb = true,
    }) =>
        tester.pumpWidget(
          Center(
            child: RepaintBoundary(
              child: ColoredBox(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: StillPaint(
                    painter: _CountingPainter(color, painted),
                    margin: 10,
                    scale: 2,
                    isWeb: isWeb,
                    child: SizedBox.square(dimension: side),
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets('paints again only for another size or look', (tester) async {
      await show(tester);
      final paint = tester.renderObject(find.byType(CustomPaint));
      paint.markNeedsPaint();
      await tester.pump();
      await show(tester);
      expect(painted, [const Size(60, 60)]);

      await show(tester, side: 80);
      expect(painted, [const Size(60, 60), const Size(80, 80)]);

      await show(tester, side: 80, color: Colors.teal);
      expect(painted, hasLength(3));
    });

    testWidgets('looks like the original', (tester) async {
      Future<List<int>> pixels({required bool isWeb}) async {
        await show(tester, isWeb: isWeb);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byType(RepaintBoundary).last,
        );
        return (await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData();
          image.dispose();
          return data!.buffer.asUint8List();
        }))!;
      }

      final original = await pixels(isWeb: false);
      final copy = await pixels(isWeb: true);
      expect(copy, hasLength(original.length));
      var most = 0;
      for (var i = 0; i < copy.length; i++) {
        most = max(most, (copy[i] - original[i]).abs());
      }
      expect(most, lessThan(6));
    });
  });
}
