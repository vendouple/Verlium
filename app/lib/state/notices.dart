import 'dart:async';

import 'package:flutter/foundation.dart';

/// One short message to the user ("Copied", "Audio Overview is ready", "Upload failed").
class Notice {
  final String message;
  final String level; // info | success | warn | error
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onTap;
  Notice(this.message, {this.level = 'info', this.actionLabel, this.onAction, this.onTap});
}

/// The app's single notification queue. Everything that tells the user something in passing goes through
/// here, so it all looks the same: a pill at the top on phones, bottom-left on desktop (NoticeHost).
class Notices extends ChangeNotifier {
  Notices._();
  static final Notices I = Notices._();

  final List<Notice> items = [];

  /// Phones show one at a time, desktop up to three.
  static const maxShown = 3;

  void show(String message, {String level = 'info', String? actionLabel, VoidCallback? onAction, VoidCallback? onTap}) {
    final n = Notice(message, level: level, actionLabel: actionLabel, onAction: onAction, onTap: onTap);
    // The same message twice in a row ("Copied", "Copied") just restarts the timer.
    items.removeWhere((e) => e.message == message);
    items.add(n);
    if (items.length > maxShown) items.removeAt(0);
    notifyListeners();
    final secs = level == 'error' ? 7 : (actionLabel != null ? 6 : 3);
    Timer(Duration(seconds: secs), () => dismiss(n));
  }

  void dismiss(Notice n) {
    if (items.remove(n)) notifyListeners();
  }
}
