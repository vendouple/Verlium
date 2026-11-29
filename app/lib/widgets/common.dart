import 'package:flutter/material.dart';

import '../state/notices.dart';
import '../theme.dart';

class MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? trailing;
  const MenuRow(this.icon, this.label, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(icon, size: 20, color: context.v.iconMuted),
        const SizedBox(width: 12),
        Expanded(child: Text(label, style: vText(14, 20))),
        if (trailing != null) ...[
          const SizedBox(width: 12),
          Text(trailing!, style: vText(12, 16, color: context.v.textMuted)),
        ],
      ]);
}

/// The phone-style drawer used for menus and pickers: slides up from the bottom, with a drag handle,
/// rounded top corners and room for the home indicator. [title] is optional.
Future<T?> showVSheet<T>(BuildContext context, {required WidgetBuilder builder, String? title}) {
  final v = context.v;
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: v.panel,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (c) => SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom + 8),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Text(title, style: vText(18, 24, weight: FontWeight.w600, color: v.textTitle)),
              ),
            builder(c),
          ]),
        ),
      ),
    ),
  );
}

class ErrorBox extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const ErrorBox({super.key, required this.message, this.onRetry});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Icon(Icons.error_outline, color: context.v.error),
          const SizedBox(width: 12),
          Expanded(child: Text(message, style: TextStyle(color: context.v.error))),
          if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Retry')),
        ]),
      );
}

Future<String?> promptText(BuildContext context,
    {required String title, String initial = '', String label = '', int maxLines = 1, String action = 'Save'}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 480,
        child: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: maxLines,
          decoration: InputDecoration(labelText: label),
          onSubmitted: maxLines == 1 ? (v) => Navigator.pop(c, v) : null,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(action)),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, {required String title, required String body, String action = 'OK'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(action)),
      ],
    ),
  );
  return r ?? false;
}

/// Short message to the user. Goes through [Notices] so every notification in the app looks the same.
/// Without a [level], failures ("Couldn't…", "Failed…") show as errors and short confirmations
/// ("Copied", "Saved to notes") as success.
void toast(BuildContext context, String msg, {String? level, String? actionLabel, VoidCallback? onAction}) =>
    Notices.I.show(msg, level: level ?? guessLevel(msg), actionLabel: actionLabel, onAction: onAction);

String guessLevel(String msg) {
  final m = msg.toLowerCase();
  if (RegExp(r"^(couldn.t|could not|can.t|cannot|failed|error|unable)|\b(failed|error)\b").hasMatch(m)) return 'error';
  if (RegExp(r'^(copied|saved|deleted|removed|added|updated|renamed|done|created)\b').hasMatch(m)) return 'success';
  return 'info';
}

/// Rounded side panel surface (UI-SPEC §2.2: bg panel, radius 32, padding 8).
class PanelCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const PanelCard({super.key, required this.child, this.padding = const EdgeInsets.all(8)});

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(color: context.v.panel, borderRadius: BorderRadius.circular(32)),
        padding: padding,
        clipBehavior: Clip.antiAlias,
        child: child,
      );
}

/// "Sources  [⇤]" style panel header.
class PanelHeader extends StatelessWidget {
  final String title;
  final Widget? leading;
  final List<Widget> actions;
  const PanelHeader({super.key, required this.title, this.leading, this.actions = const []});

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 48,
        child: Row(children: [
          const SizedBox(width: 8),
          if (leading != null) leading!,
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: vText(15, 20, weight: FontWeight.w500, color: context.v.textStrong)),
          ),
          ...actions,
        ]),
      );
}

String relTime(DateTime? t) {
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}

/// A dashed rounded outline drawn over [child] when [visible] (incognito chats).
class DashedOutline extends StatelessWidget {
  final bool visible;
  final Color color;
  final double radius;
  final Widget child;
  const DashedOutline({super.key, required this.visible, required this.color, required this.child, this.radius = 24});

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: EdgeInsets.all(visible ? 4 : 0),
        child: CustomPaint(
          foregroundPainter: visible ? _DashedPainter(color, radius) : null,
          child: child,
        ),
      );
}

class _DashedPainter extends CustomPainter {
  final Color color;
  final double radius;
  _DashedPainter(this.color, this.radius);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: .7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)).deflate(.75));
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 10) {
        canvas.drawPath(m.extractPath(d, (d + 5).clamp(0, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedPainter old) => old.color != color || old.radius != radius;
}
