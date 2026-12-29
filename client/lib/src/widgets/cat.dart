import 'package:flutter/material.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/theme/cats.dart';

/// A cat's face. Decoration: the name always stands beside it as text.
class CatFace extends StatelessWidget {
  final Coat coat;
  final double size;

  const CatFace(this.coat, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(size: Size.square(size), painter: _CatPainter(coat)),
      );
}

/// The face of one person or bot.
class CatOf extends StatelessWidget {
  final Principal cat;
  final double size;

  const CatOf(this.cat, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) =>
      CatFace(CatCoats.of(context, cat), size: size);
}

/// Who a chat is with: one cat, or two of a group.
class ConversationCats extends StatelessWidget {
  final Conversation conversation;
  final String? mySub;

  const ConversationCats(this.conversation, {super.key, this.mySub});

  @override
  Widget build(BuildContext context) {
    final others = conversation.members.where((m) => !m.isSelf(mySub)).toList();
    final cats = others.isEmpty ? conversation.members : others;
    return SizedBox(
      width: 58,
      height: 54,
      child: switch (cats) {
        [] => const Icon(Icons.pets_rounded, size: 32),
        [final only] => Center(child: CatOf(only, size: 48)),
        [final first, final second, ...] => Stack(
            children: [
              Positioned(left: 0, top: 1, child: CatOf(first, size: 37)),
              Positioned(right: 0, bottom: 0, child: CatOf(second, size: 37)),
            ],
          ),
      },
    );
  }
}

class _CatPainter extends CustomPainter {
  final Coat coat;

  const _CatPainter(this.coat);

  static final Path _head = Path()
    ..moveTo(12, 46)
    ..lineTo(15, 13)
    ..quadraticBezierTo(17, 7, 22, 10)
    ..lineTo(44, 26)
    ..lineTo(56, 26)
    ..lineTo(78, 10)
    ..quadraticBezierTo(83, 7, 85, 13)
    ..lineTo(88, 46)
    ..lineTo(88, 64)
    ..quadraticBezierTo(88, 90, 60, 90)
    ..lineTo(40, 90)
    ..quadraticBezierTo(12, 90, 12, 64)
    ..close();

  static final Path _ears = Path()
    ..addPolygon(const [Offset(19, 32), Offset(21.5, 17), Offset(34, 27)], true)
    ..addPolygon(
        const [Offset(81, 32), Offset(78.5, 17), Offset(66, 27)], true);

  static final Path _nose = Path()
    ..addPolygon(const [Offset(46, 70), Offset(54, 70), Offset(50, 75)], true);

  static const _left = Offset(36, 58);
  static const _right = Offset(64, 58);

  @override
  void paint(Canvas canvas, Size size) {
    // The drawing fills (6, 2) to (94, 94).
    canvas
      ..save()
      ..scale(size.width / 92)
      ..translate(-4, -2);
    Paint fill(Color color) => Paint()..color = color;
    void oval(Offset at, double rx, double ry, Color color) => canvas.drawOval(
          Rect.fromCenter(center: at, width: rx * 2, height: ry * 2),
          fill(color),
        );
    void lines(Color color, double width, List<(Offset, Offset)> all) {
      final pen = fill(color)
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round;
      for (final (from, to) in all) {
        canvas.drawLine(from, to, pen);
      }
    }

    canvas.drawPath(_head, fill(coat.fur));
    if (coat.pattern == CatPattern.calico) {
      canvas
        ..save()
        ..clipPath(_head)
        ..drawOval(const Rect.fromLTRB(4, 0, 46, 62), fill(const Color(0xFFEF9A54)))
        ..drawOval(const Rect.fromLTRB(60, 2, 104, 50), fill(const Color(0xFF55506B)))
        ..restore();
    }
    canvas.drawPath(_ears, fill(coat.ear));

    var eye = const Color(0xFF2E1F5E);
    var slit = false;
    switch (coat.pattern) {
      case CatPattern.plain || CatPattern.calico:
        break;
      case CatPattern.greenEyes:
        (eye, slit) = (const Color(0xFFA9E07A), true);
      case CatPattern.tuxedo:
        (eye, slit) = (const Color(0xFFF4D35E), true);
        canvas.drawPath(
          Path()
            ..moveTo(50, 50)
            ..cubicTo(38, 60, 30, 72, 33, 90)
            ..lineTo(67, 90)
            ..cubicTo(70, 72, 62, 60, 50, 50),
          fill(Colors.white),
        );
      case CatPattern.ginger:
        lines(const Color(0xFFC4662B), 4, const [
          (Offset(44, 27), Offset(44, 39)),
          (Offset(50, 25), Offset(50, 40)),
          (Offset(56, 27), Offset(56, 39)),
        ]);
        oval(const Offset(50, 77), 17, 13, const Color(0xFFFFF1E3));
      case CatPattern.stripes:
        lines(const Color(0xFF7A4A18), 5, const [
          (Offset(42, 27), Offset(45, 40)),
          (Offset(50, 25), Offset(50, 40)),
          (Offset(58, 27), Offset(55, 40)),
          (Offset(14, 56), Offset(27, 59)),
          (Offset(14, 68), Offset(26, 67)),
          (Offset(86, 56), Offset(73, 59)),
          (Offset(86, 68), Offset(74, 67)),
        ]);
      case CatPattern.spots:
        for (final at in const [
          Offset(40, 31), Offset(52, 28), Offset(62, 34), Offset(20, 60), //
          Offset(24, 72), Offset(80, 60), Offset(76, 73),
        ]) {
          oval(at, 4.5, 3.5, const Color(0xFF7A4F22));
        }
      case CatPattern.siamese:
        eye = const Color(0xFF3D8FD1);
        oval(const Offset(50, 72), 21, 17, const Color(0xFF8A6A55));
        slit = true;
    }
    oval(_left, 5.5, 7, eye);
    oval(_right, 5.5, 7, eye);
    if (slit) {
      oval(_left, 2, 5, const Color(0xFF15171D));
      oval(_right, 2, 5, const Color(0xFF15171D));
    } else {
      canvas
        ..drawCircle(const Offset(37.5, 55.5), 1.8, fill(Colors.white))
        ..drawCircle(const Offset(65.5, 55.5), 1.8, fill(Colors.white));
    }
    canvas
      ..drawPath(_nose, fill(const Color(0xFFF27BAA)))
      ..restore();
  }

  @override
  bool shouldRepaint(_CatPainter oldDelegate) => oldDelegate.coat != coat;
}

/// The two ears on top of a message or the lounge card. Always 58 by 17 in
/// shape; [width] scales it.
class CatEars extends StatelessWidget {
  final Color color;
  final Color inner;
  final double width;

  const CatEars({
    super.key,
    required this.color,
    required this.inner,
    this.width = 58,
  });

  double get height => width * 17 / 58;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size(width, height),
        painter: _EarsPainter(color, inner),
      );
}

class _EarsPainter extends CustomPainter {
  final Color color;
  final Color inner;

  const _EarsPainter(this.color, this.inner);

  static final Path _outer = Path()
    ..moveTo(1, 17)
    ..lineTo(4, 3)
    ..quadraticBezierTo(5, 0, 8, 2)
    ..lineTo(24, 17)
    ..close()
    ..moveTo(34, 17)
    ..lineTo(50, 2)
    ..quadraticBezierTo(53, 0, 54, 3)
    ..lineTo(57, 17)
    ..close();

  static final Path _inner = Path()
    ..addPolygon(const [Offset(5.5, 15), Offset(7.5, 6), Offset(16, 15)], true)
    ..addPolygon(
        const [Offset(52.5, 15), Offset(50.5, 6), Offset(42, 15)], true);

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 58)
      ..drawPath(_outer, Paint()..color = color)
      ..drawPath(_inner, Paint()..color = inner)
      ..restore();
  }

  @override
  bool shouldRepaint(_EarsPainter old) =>
      old.color != color || old.inner != inner;
}
