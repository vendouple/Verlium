import 'package:flutter/material.dart';

import '../state/notices.dart';
import '../theme.dart';

/// Phone-sized layouts: one top bar, bottom sheets instead of menus, notices at the top.
bool isPhone(BuildContext context) => MediaQuery.sizeOf(context).width < 700;

Color noticeColor(BuildContext c, String level) => switch (level) {
      'success' => c.v.success,
      'error' => c.v.error,
      'warn' => const Color(0xFFF6C344),
      _ => c.v.iconMuted,
    };

IconData noticeIcon(String level) => switch (level) {
      'success' => Icons.check_circle_rounded,
      'error' => Icons.error_rounded,
      'warn' => Icons.warning_amber_rounded,
      _ => Icons.info_outline_rounded,
    };

/// Draws [Notices]: on phones the newest one as a pill under the status bar (out of the way of the
/// composer and keyboard, swipe up to dismiss); on desktop a small stack in the bottom-left corner.
class NoticeHost extends StatelessWidget {
  final double desktopLeft, desktopBottom;
  const NoticeHost({super.key, this.desktopLeft = 12, this.desktopBottom = 12});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Notices.I,
        builder: (context, _) {
          final items = Notices.I.items;
          if (isPhone(context)) {
            final top = MediaQuery.paddingOf(context).top + 8;
            return Positioned(
              top: top,
              left: 12,
              right: 12,
              child: Align(
                alignment: Alignment.topCenter,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position: Tween(begin: const Offset(0, -0.6), end: Offset.zero).animate(a),
                      child: child,
                    ),
                  ),
                  child: items.isEmpty
                      ? const SizedBox.shrink()
                      : Dismissible(
                          key: ObjectKey(items.last),
                          direction: DismissDirection.up,
                          onDismissed: (_) => Notices.I.dismiss(items.last),
                          child: NoticePill(notice: items.last, phone: true),
                        ),
                ),
              ),
            );
          }
          return Positioned(
            left: desktopLeft,
            bottom: desktopBottom,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final n in items)
                  Padding(
                    key: ObjectKey(n),
                    padding: const EdgeInsets.only(top: 8),
                    child: _SlideIn(child: NoticePill(notice: n, phone: false)),
                  ),
              ],
            ),
          );
        },
      );
}

class _SlideIn extends StatefulWidget {
  final Widget child;
  const _SlideIn({required this.child});

  @override
  State<_SlideIn> createState() => _SlideInState();
}

class _SlideInState extends State<_SlideIn> with SingleTickerProviderStateMixin {
  late final _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 220))..forward();

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = CurvedAnimation(parent: _a, curve: Curves.easeOutCubic);
    return FadeTransition(
      opacity: curve,
      child: SlideTransition(
        position: Tween(begin: const Offset(-0.3, 0), end: Offset.zero).animate(curve),
        child: widget.child,
      ),
    );
  }
}

/// The one notification style: a rounded pill, an icon tinted by level, the message, an optional action.
class NoticePill extends StatelessWidget {
  final Notice notice;
  final bool phone;
  const NoticePill({super.key, required this.notice, required this.phone});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final n = notice;
    return Material(
      color: v.panel,
      elevation: 6,
      shadowColor: Colors.black54,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(phone ? 24 : 16), side: BorderSide(color: v.outline)),
      child: InkWell(
        borderRadius: BorderRadius.circular(phone ? 24 : 16),
        onTap: () {
          Notices.I.dismiss(n);
          n.onTap?.call();
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: phone ? 520 : 380, minHeight: 44),
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, 8, n.actionLabel != null ? 6 : 16, 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(noticeIcon(n.level), size: 18, color: noticeColor(context, n.level)),
              const SizedBox(width: 10),
              Flexible(
                child: Text(n.message,
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.textStrong)),
              ),
              if (n.actionLabel != null) ...[
                const SizedBox(width: 4),
                TextButton(
                  onPressed: () {
                    Notices.I.dismiss(n);
                    n.onAction?.call();
                  },
                  child: Text(n.actionLabel!),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
