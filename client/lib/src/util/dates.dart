import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Dates and times as people say them. Everything the app shows comes from here.
extension FriendlyDate on DateTime {
  static bool _isDaysAgo(DateTime local, int days) {
    final now = DateTime.now();
    return DateUtils.isSameDay(
      local,
      DateTime(now.year, now.month, now.day - days),
    );
  }

  /// "Today", "Yesterday", "Monday, December 28", or with the year if it isn't
  /// this one. Above the first message of a day.
  String get dayLabel {
    final local = toLocal();
    if (_isDaysAgo(local, 0)) return 'Today';
    if (_isDaysAgo(local, 1)) return 'Yesterday';
    return local.year == DateTime.now().year
        ? DateFormat.MMMMEEEEd().format(local)
        : DateFormat.yMMMMd().format(local);
  }

  /// "6:14 PM", "Yesterday", "Sunday", "Dec 3" or "Dec 3, 2025". For lists.
  String get shortLabel {
    final local = toLocal();
    if (_isDaysAgo(local, 0)) return DateFormat.jm().format(local);
    if (_isDaysAgo(local, 1)) return 'Yesterday';
    for (var days = 2; days < 7; days++) {
      if (_isDaysAgo(local, days)) return DateFormat.EEEE().format(local);
    }
    return local.year == DateTime.now().year
        ? DateFormat.MMMd().format(local)
        : DateFormat.yMMMd().format(local);
  }
}
