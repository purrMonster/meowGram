import 'package:flutter/material.dart';
import 'package:meowgram_client/src/models/conversation.dart';

/// What is drawn on a cat's face besides its fur.
enum CatPattern {
  plain,
  tuxedo,
  ginger,
  stripes,
  spots,
  siamese,
  calico,
  greenEyes,
}

/// A cat's looks: its face, its message bubbles and the light it gives a chat.
/// Every person and bot has one, so that who is talking shows before the name
/// is read.
enum Coat {
  tuxedo(
    CatPattern.tuxedo,
    fur: Color(0xFF434B60),
    ear: Color(0xFFA3ABC0),
    glow: Color(0xFF6088CD),
    bubble: Color(0xFFBFCEE5),
    darkBubble: Color(0xFF2F3849),
  ),
  ginger(
    CatPattern.ginger,
    fur: Color(0xFFF0954A),
    ear: Color(0xFFFFD9BD),
    glow: Color(0xFFF48C3A),
    bubble: Color(0xFFFFC591),
    darkBubble: Color(0xFF54351F),
  ),
  silver(
    CatPattern.plain,
    fur: Color(0xFFA9A4BA),
    ear: Color(0xFFF7B2D0),
    glow: Color(0xFF8C6CF0),
    bubble: Color(0xFFDAD1F7),
    darkBubble: Color(0xFF3A3357),
  ),
  siamese(
    CatPattern.siamese,
    fur: Color(0xFFEBDCC6),
    ear: Color(0xFF6B4C3C),
    glow: Color(0xFF2FA79B),
    bubble: Color(0xFFB9E2DB),
    darkBubble: Color(0xFF1E423E),
  ),
  calico(
    CatPattern.calico,
    fur: Color(0xFFF3EAE2),
    ear: Color(0xFFF7B2D0),
    glow: Color(0xFFE8668F),
    bubble: Color(0xFFFBC8D7),
    darkBubble: Color(0xFF572A3A),
  ),
  brownTabby(
    CatPattern.stripes,
    fur: Color(0xFFAF8763),
    ear: Color(0xFFEBD3BF),
    glow: Color(0xFF7FA640),
    bubble: Color(0xFFD2E1AE),
    darkBubble: Color(0xFF394522),
  ),
  white(
    CatPattern.plain,
    fur: Color(0xFFE4DFEF),
    ear: Color(0xFFF7B2D0),
    glow: Color(0xFF35A5DC),
    bubble: Color(0xFFB8E1F5),
    darkBubble: Color(0xFF1B4256),
  ),
  black(
    CatPattern.greenEyes,
    fur: Color(0xFF4A4258),
    ear: Color(0xFF9084A6),
    glow: Color(0xFFB65BD6),
    bubble: Color(0xFFEAC8F2),
    darkBubble: Color(0xFF482A52),
  ),

  // The bots, by the names they have.
  toyger(
    CatPattern.stripes,
    fur: Color(0xFFE0A24E),
    ear: Color(0xFFFBE0B8),
    glow: Color(0xFFE8B230),
    bubble: Color(0xFFFBE6B6),
    darkBubble: Color(0xFF4A3B17),
  ),
  chartreux(
    CatPattern.plain,
    fur: Color(0xFF7F93AE),
    ear: Color(0xFFCFDAE8),
    glow: Color(0xFF7892B0),
    bubble: Color(0xFFCAD7DF),
    darkBubble: Color(0xFF2B3B44),
  ),
  bengal(
    CatPattern.spots,
    fur: Color(0xFFD9A566),
    ear: Color(0xFFF6DDBB),
    glow: Color(0xFFD68C50),
    bubble: Color(0xFFF5D8B6),
    darkBubble: Color(0xFF4B3420),
  );

  final CatPattern pattern;
  final Color fur;
  final Color ear;

  /// The light this cat gives a chat.
  final Color glow;
  final Color bubble;
  final Color darkBubble;

  const Coat(
    this.pattern, {
    required this.fur,
    required this.ear,
    required this.glow,
    required this.bubble,
    required this.darkBubble,
  });

  Color bubbleFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkBubble : bubble;

  static const List<Coat> people = [
    tuxedo, ginger, silver, siamese, calico, brownTabby, white, black, //
  ];
  static const List<Coat> bots = [toyger, chartreux, bengal];

  /// Never grows past what a browser counts exactly, so that a person is the
  /// same cat on every device.
  static int _hash(String text) {
    var hash = 7;
    for (final unit in text.codeUnits) {
      hash = (hash * 31 + unit) & 0x3fffffff;
    }
    return hash;
  }

  /// For someone nothing else is known about.
  static Coat of(Principal cat) {
    if (!cat.isBot) return people[_hash(cat.id) % people.length];
    final name = cat.label.toLowerCase();
    return bots.where((b) => name.contains(b.name)).firstOrNull ??
        bots[_hash(cat.id) % bots.length];
  }
}

/// Gives the people of a household different coats, as long as there are
/// enough. The order they are met in doesn't matter.
class CoatBook {
  final Set<Principal> _known = {};
  Map<Principal, Coat> _coats = const {};

  /// Returns whether somebody's coat changed or was added.
  bool meet(Iterable<Principal> cats) {
    final before = _known.length;
    _known.addAll(cats.where((c) => !c.isBot && c.id.isNotEmpty));
    if (_known.length == before) return false;
    final free = [...Coat.people];
    final coats = <Principal, Coat>{};
    for (final cat in _known.toList()..sort((a, b) => a.id.compareTo(b.id))) {
      if (free.isEmpty) free.addAll(Coat.people);
      var coat = Coat.of(cat);
      while (!free.contains(coat)) {
        coat = Coat.people[(coat.index + 1) % Coat.people.length];
      }
      free.remove(coat);
      coats[cat] = coat;
    }
    _coats = coats;
    return true;
  }

  Coat of(Principal cat) => _coats[cat] ?? Coat.of(cat);
}

/// Hands the [CoatBook] to the widgets below.
class CatCoats extends InheritedWidget {
  final CoatBook book;

  const CatCoats({super.key, required this.book, required super.child});

  static Coat of(BuildContext context, Principal cat) =>
      context.dependOnInheritedWidgetOfExactType<CatCoats>()?.book.of(cat) ??
      Coat.of(cat);

  /// Rebuilt when someone new was met, which may change any coat.
  @override
  bool updateShouldNotify(CatCoats oldWidget) => true;
}

/// The coloured light behind a chat, chosen in its settings and kept on this
/// device. [cats] takes the colours of whoever is in it.
enum ChatLight {
  cats('From the cats', null),
  violet('Violet', (Color(0xFF8C6CF0), Color(0xFF6366F1))),
  teal('Teal', (Color(0xFF0EA5E9), Color(0xFF14B8A6))),
  rose('Rose', (Color(0xFFEC4899), Color(0xFF9333EA)));

  final String label;
  final (Color, Color)? colors;

  const ChatLight(this.label, this.colors);

  /// meowGram's own light: the chat list, signing in and the lounge.
  static const home = (Color(0xFF8C6CF0), Color(0xFF8C6CF0));
  static const lounge = (Color(0xFF8C6CF0), Color(0xFFF48C3A));

  (Color, Color) resolve(Conversation chat, String? mySub, CoatBook coats) {
    if (colors != null) return colors!;
    if (chat.isLounge) return lounge;
    final others = [
      for (final m in chat.members)
        if (!m.isSelf(mySub)) coats.of(m).glow,
    ];
    return others.isEmpty ? home : (others.first, others.last);
  }
}
