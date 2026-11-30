import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../api/models.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'activity_glyphs.dart';
import 'common.dart';
import 'rich_content.dart';

/// What a turn is called in the rail and the header: the model's short title, else the start of the prompt.
String turnTitle(ChatMessage user) {
  final s = user.summary?.trim();
  if (s != null && s.isNotEmpty) return s;
  final t = user.content.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return user.attachments.isNotEmpty ? 'Attached ${user.attachments.first.kind}' : 'Question';
  return t.length > 70 ? '${t.substring(0, 70)}…' : t;
}

// ---- jump to latest ------------------------------------------------------------------------

/// Round ↓ button over the chat when you've scrolled up from the newest message.
class JumpToLatest extends StatelessWidget {
  final bool visible;
  final VoidCallback onPressed;
  const JumpToLatest({super.key, required this.visible, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: AnimatedSlide(
          offset: visible ? Offset.zero : const Offset(0, .4),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: Material(
            color: v.panel,
            shape: CircleBorder(side: BorderSide(color: v.outline)),
            elevation: 2,
            child: IconButton(
              tooltip: 'Jump to latest',
              onPressed: onPressed,
              icon: Icon(Icons.arrow_downward_rounded, size: 20, color: v.textStrong),
            ),
          ),
        ),
      ),
    );
  }
}

// ---- prompt rail ---------------------------------------------------------------------------

/// One entry on the rail: a question and the answer after it.
class RailItem {
  final ChatMessage user;
  final ChatMessage? answer;
  RailItem(this.user, this.answer);
}

/// A column of short lines down the side of the chat, one per question (like ChatGPT's). Hover a line to see
/// what was asked and answered, click to jump there. Phones: tap the rail for a list in a drawer.
class PromptRail extends StatefulWidget {
  final List<RailItem> items;
  final int current;
  final void Function(int index) onJump;
  final bool phone;
  const PromptRail({super.key, required this.items, required this.current, required this.onJump, this.phone = false});

  @override
  State<PromptRail> createState() => _PromptRailState();
}

class _PromptRailState extends State<PromptRail> {
  int? _hover;
  OverlayEntry? _card;
  final _link = LayerLink();

  @override
  void dispose() {
    _card?.remove();
    super.dispose();
  }

  void _showCard(int i, double y) {
    _card?.remove();
    final item = widget.items[i];
    _card = OverlayEntry(
      builder: (context) => Positioned(
        width: 300,
        child: CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.topLeft,
          followerAnchor: Alignment.topRight,
          offset: Offset(-8, y - 18),
          child: IgnorePointer(child: _RailCard(item: item)),
        ),
      ),
    );
    Overlay.of(context).insert(_card!);
  }

  void _hideCard() {
    _card?.remove();
    _card = null;
  }

  static const _gap = 10.0;

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final n = widget.items.length;
    // Long chats: squeeze the lines together so the rail never needs to scroll.
    return LayoutBuilder(builder: (context, c) {
      final gap = n * _gap > c.maxHeight * .7 ? (c.maxHeight * .7 / n).clamp(3.0, _gap) : _gap;
      final rail = CompositedTransformTarget(
        link: _link,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < n; i++)
              MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: widget.phone
                    ? null
                    : (_) {
                        setState(() => _hover = i);
                        _showCard(i, i * gap);
                      },
                onExit: widget.phone
                    ? null
                    : (_) {
                        if (_hover == i) setState(() => _hover = null);
                        _hideCard();
                      },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _hideCard();
                    widget.phone ? _openSheet(context) : widget.onJump(i);
                  },
                  child: SizedBox(
                    width: 28,
                    height: gap,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        width: i == _hover ? 22 : (i == widget.current ? 18 : 12),
                        height: 2,
                        decoration: BoxDecoration(
                          color: i == _hover || i == widget.current ? v.textStrong : v.iconMuted.withValues(alpha: .55),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
      return rail;
    });
  }

  void _openSheet(BuildContext context) => showVSheet<void>(
        context,
        title: 'In this chat',
        builder: (c) {
          final v = c.v;
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * .6),
            child: ListView(shrinkWrap: true, children: [
              for (var i = 0; i < widget.items.length; i++)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
                  leading: Icon(Icons.chat_bubble_outline, size: 18, color: i == widget.current ? v.primary : v.iconMuted),
                  title: Text(turnTitle(widget.items[i].user),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: vText(15, 20, weight: FontWeight.w500, color: v.textStrong)),
                  subtitle: widget.items[i].answer?.summary == null
                      ? null
                      : Text(widget.items[i].answer!.summary!,
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: vText(13, 18, color: v.textMuted)),
                  onTap: () {
                    Navigator.pop(c);
                    widget.onJump(i);
                  },
                ),
            ]),
          );
        },
      );
}

class _RailCard extends StatelessWidget {
  final RailItem item;
  const _RailCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final summary = item.answer?.summary;
    return Material(
      color: v.panel,
      elevation: 6,
      shadowColor: Colors.black54,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: v.outline)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(turnTitle(item.user),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: vText(15, 20, weight: FontWeight.w600, color: v.textTitle)),
          if (summary != null && summary.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(summary, maxLines: 4, overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.textMuted)),
          ],
        ]),
      ),
    );
  }
}

// ---- ask about part of an answer ------------------------------------------------------------

/// Floating "Ask about this" chip shown next to a text selection.
class AskChip extends StatelessWidget {
  final VoidCallback onPressed;
  const AskChip({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Material(
      color: v.panel,
      elevation: 4,
      shape: StadiumBorder(side: BorderSide(color: v.outline)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.format_quote_rounded, size: 16, color: v.textStrong),
            const SizedBox(width: 6),
            Text('Ask about this', style: vText(13, 18, weight: FontWeight.w500, color: v.textStrong)),
          ]),
        ),
      ),
    );
  }
}

/// Covers an answer while you box the part you mean (maths, a visual, anything that can't be selected as text).
/// Drag to draw the box; then drag inside it to move it, or its corners and edges to resize it. Dragging near the
/// top or bottom of the chat scrolls it, so the box can cover more than one screen; the mouse wheel scrolls too.
/// *Ask about this* (or Enter) calls [onDone] with the box in the answer's coordinates; cancel (or Esc) with null.
class SnipOverlay extends StatefulWidget {
  final void Function(Rect? rect) onDone;
  const SnipOverlay({super.key, required this.onDone});

  @override
  State<SnipOverlay> createState() => _SnipOverlayState();
}

enum _Grip { draw, move, tl, tr, bl, br, t, b, l, r }

class _SnipOverlayState extends State<SnipOverlay> {
  static const _handle = 14.0; // how close to a corner or edge counts as grabbing it
  static const _edge = 56.0; // distance from the chat's top/bottom where dragging scrolls it
  static const _minSize = 12.0;

  final _focus = FocusNode();
  Rect? _rect;
  _Grip? _grip; // what's being dragged
  _Grip? _hover;
  Rect? _from; // the box when the drag started
  Offset _start = Offset.zero; // where the drag started (local)
  Offset? _global; // pointer during the drag
  Timer? _auto;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _auto?.cancel();
    _focus.dispose();
    super.dispose();
  }

  Size get _size => (context.findRenderObject() as RenderBox).size;

  bool get _ready => _rect != null && _grip == null && _rect!.width >= _minSize && _rect!.height >= _minSize;

  _Grip _gripAt(Offset p) {
    final r = _rect;
    if (r == null) return _Grip.draw;
    bool near(double a, double b) => (a - b).abs() <= _handle;
    final inX = p.dx >= r.left - _handle && p.dx <= r.right + _handle;
    final inY = p.dy >= r.top - _handle && p.dy <= r.bottom + _handle;
    if (!inX || !inY) return _Grip.draw;
    final l = near(p.dx, r.left), rt = near(p.dx, r.right), t = near(p.dy, r.top), b = near(p.dy, r.bottom);
    if (t && l) return _Grip.tl;
    if (t && rt) return _Grip.tr;
    if (b && l) return _Grip.bl;
    if (b && rt) return _Grip.br;
    if (t) return _Grip.t;
    if (b) return _Grip.b;
    if (l) return _Grip.l;
    if (rt) return _Grip.r;
    return r.contains(p) ? _Grip.move : _Grip.draw;
  }

  void _dragTo(Offset p) {
    final bounds = Offset.zero & _size;
    p = Offset(p.dx.clamp(0, bounds.width), p.dy.clamp(0, bounds.height));
    final f = _from ?? Rect.fromPoints(_start, _start);
    final Rect r;
    switch (_grip) {
      case _Grip.draw || null:
        r = Rect.fromPoints(_start, p);
      case _Grip.move:
        final d = p - _start;
        r = f.shift(Offset(d.dx.clamp(-f.left, bounds.width - f.right), d.dy.clamp(-f.top, bounds.height - f.bottom)));
      case _Grip.tl:
        r = Rect.fromPoints(p, f.bottomRight);
      case _Grip.tr:
        r = Rect.fromPoints(Offset(f.left, p.dy), Offset(p.dx, f.bottom));
      case _Grip.bl:
        r = Rect.fromPoints(Offset(p.dx, f.top), Offset(f.right, p.dy));
      case _Grip.br:
        r = Rect.fromPoints(f.topLeft, p);
      case _Grip.t:
        r = Rect.fromPoints(Offset(f.left, p.dy), f.bottomRight);
      case _Grip.b:
        r = Rect.fromPoints(f.topLeft, Offset(f.right, p.dy));
      case _Grip.l:
        r = Rect.fromPoints(Offset(p.dx, f.top), f.bottomRight);
      case _Grip.r:
        r = Rect.fromPoints(f.topLeft, Offset(p.dx, f.bottom));
    }
    setState(() => _rect = r.intersect(bounds));
  }

  void _panStart(DragStartDetails d) {
    _grip = _gripAt(d.localPosition);
    _from = _rect;
    _start = d.localPosition;
    _global = d.globalPosition;
    if (_grip == _Grip.draw) _rect = Rect.fromPoints(_start, _start);
    _auto ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScroll());
    setState(() {});
  }

  void _panUpdate(DragUpdateDetails d) {
    _global = d.globalPosition;
    _dragTo(d.localPosition);
  }

  void _panEnd() {
    _auto?.cancel();
    _auto = null;
    _global = null;
    setState(() {
      // A click without a real drag keeps the previous box.
      if (_rect != null && (_rect!.width < _minSize || _rect!.height < _minSize)) _rect = _from;
      _grip = null;
    });
  }

  /// Scrolls the chat while the pointer is held near its top or bottom, keeping the box under the pointer.
  void _autoScroll() {
    final g = _global;
    if (g == null || !mounted) return;
    final scrollable = Scrollable.maybeOf(context);
    final view = scrollable?.context.findRenderObject() as RenderBox?;
    if (scrollable == null || view == null || !view.attached) return;
    final top = view.localToGlobal(Offset.zero).dy, bottom = top + view.size.height;
    var speed = 0.0;
    if (g.dy < top + _edge) speed = -(top + _edge - g.dy).clamp(0, _edge * 2) / _edge * 20;
    if (g.dy > bottom - _edge) speed = (g.dy - (bottom - _edge)).clamp(0, _edge * 2) / _edge * 20;
    if (speed == 0) return;
    final pos = scrollable.position;
    final to = (pos.pixels + speed).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (to == pos.pixels) return;
    pos.jumpTo(to);
    final me = context.findRenderObject() as RenderBox?;
    if (me != null && me.attached) _dragTo(me.globalToLocal(g));
  }

  MouseCursor _cursor(_Grip? g) => switch (g) {
        _Grip.move => _grip == _Grip.move ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
        _Grip.tl || _Grip.br => SystemMouseCursors.resizeUpLeftDownRight,
        _Grip.tr || _Grip.bl => SystemMouseCursors.resizeUpRightDownLeft,
        _Grip.t || _Grip.b => SystemMouseCursors.resizeUpDown,
        _Grip.l || _Grip.r => SystemMouseCursors.resizeLeftRight,
        _ => SystemMouseCursors.precise,
      };

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Focus(
      focusNode: _focus,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.escape) {
          widget.onDone(null);
          return KeyEventResult.handled;
        }
        if ((e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) && _ready) {
          widget.onDone(_rect);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: LayoutBuilder(builder: (context, c) {
        final r = _rect;
        // The buttons sit under the box, or above it when the box reaches the bottom of the answer.
        final barBelow = r != null && r.bottom + 52 <= c.maxHeight;
        // The buttons are siblings of the drag area, not inside it, so they take taps.
        return Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                child: MouseRegion(
                  cursor: _cursor(_grip ?? _hover),
                  onHover: (e) {
                    final g = _gripAt(e.localPosition);
                    if (g != _hover) setState(() => _hover = g);
                  },
                  child: RawGestureDetector(
                    behavior: HitTestBehavior.opaque,
                    gestures: {
                      _EagerPan: GestureRecognizerFactoryWithHandlers<_EagerPan>(_EagerPan.new, (g) {
                        g
                          ..onStart = _panStart
                          ..onUpdate = _panUpdate
                          ..onEnd = ((_) => _panEnd())
                          ..onCancel = _panEnd;
                      }),
                    },
                    child: CustomPaint(painter: _SnipPainter(r, v.primary, handles: r != null)),
                  ),
                ),
              ),
              if (r == null)
                Positioned(
                  // At the bottom, next to the box button that started this (the top may be off screen).
                  bottom: 8,
                  right: 8,
                  child: _Pill(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(
                        child: Text('Drag over the part you want to ask about',
                            style: vText(13, 18, color: v.textStrong)),
                      ),
                      _closeButton(),
                    ]),
                  ),
                )
              else if (_ready)
                Positioned(
                  top: barBelow ? r.bottom + 8 : null,
                  bottom: barBelow ? null : (c.maxHeight - r.top + 8).clamp(8.0, double.infinity),
                  right: (c.maxWidth - r.right).clamp(0.0, double.infinity),
                  child: _Pill(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => widget.onDone(_rect),
                        icon: const Icon(Icons.format_quote_rounded, size: 16),
                        label: const Text('Ask about this'),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Draw again',
                        iconSize: 18,
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _rect = null),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                      _closeButton(),
                    ]),
                  ),
                ),
            ]);
      }),
    );
  }

  Widget _closeButton() => IconButton(
        tooltip: 'Cancel (Esc)',
        iconSize: 18,
        visualDensity: VisualDensity.compact,
        onPressed: () => widget.onDone(null),
        icon: const Icon(Icons.close_rounded),
      );
}

/// A pan that claims the pointer as soon as it goes down, so drawing the box wins over scrolling the chat
/// (a vertical touch drag would otherwise scroll it). The chat still scrolls with the mouse wheel, and by
/// dragging near its top or bottom edge.
class _EagerPan extends PanGestureRecognizer {
  _EagerPan() {
    dragStartBehavior = DragStartBehavior.down; // the box starts where you pressed, not after the slop
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }

  @override
  String get debugDescription => 'eager pan';
}

class _Pill extends StatelessWidget {
  final Widget child;
  const _Pill({required this.child});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Material(
      color: v.panel,
      elevation: 3,
      shape: StadiumBorder(side: BorderSide(color: v.outline)),
      child: Padding(padding: const EdgeInsets.fromLTRB(12, 4, 4, 4), child: child),
    );
  }
}

class _SnipPainter extends CustomPainter {
  final Rect? rect;
  final Color color;
  final bool handles;
  _SnipPainter(this.rect, this.color, {this.handles = false});

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Paint()..color = Colors.black.withValues(alpha: .35);
    final all = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)));
    if (rect == null) {
      canvas.drawPath(all, shade);
      return;
    }
    final r = rect!;
    final hole = Path()..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)));
    canvas.drawPath(Path.combine(PathOperation.difference, all, hole), shade);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(6)),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    if (!handles) return;
    final fill = Paint()..color = color;
    final ring = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      canvas.drawCircle(p, 5, fill);
      canvas.drawCircle(p, 5, ring);
    }
  }

  @override
  bool shouldRepaint(_SnipPainter old) => old.rect != rect || old.handles != handles;
}

/// The longest side of a captured area, in pixels. GPUs refuse textures much bigger than this (some phones stop at
/// 4096), and a vision model gains nothing from more.
const maxSnipSide = 2048.0;

/// PNG of [rect] inside the RepaintBoundary under [key], on [background] (the page colour, so text stays readable
/// in light and dark mode).
///
/// 2.0.0: only the boxed area is rendered (the boundary's layer, cropped), not the whole answer. Rendering a long
/// answer whole at the screen's pixel ratio went past the GPU's texture limit, so "Ask about an area" failed or
/// sent a blank picture most of the time. It also waits for a pending frame, so it never reads a stale layer.
Future<Uint8List?> captureRegion(GlobalKey key, Rect rect, double pixelRatio, {Color background = const Color(0xFF131314)}) async {
  var boundary = key.currentContext?.findRenderObject();
  if (boundary is! RenderRepaintBoundary) return null;
  if (boundary.debugNeedsPaint || !boundary.hasSize) {
    await WidgetsBinding.instance.endOfFrame;
    boundary = key.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
  }
  final area = rect.intersect(Offset.zero & boundary.size);
  if (area.isEmpty || area.width < 2 || area.height < 2) return null;
  final ratio = math.min(pixelRatio, maxSnipSide / math.max(area.width, area.height));
  ui.Image shot;
  // ignore: invalid_use_of_protected_member
  final layer = boundary.layer;
  if (layer is OffsetLayer) {
    shot = await layer.toImage(area, pixelRatio: ratio);
  } else {
    // No layer yet (shouldn't happen once painted): the whole boundary at a ratio that fits the texture limit.
    final whole = math.min(ratio, maxSnipSide * 4 / math.max(boundary.size.width, boundary.size.height));
    final full = await boundary.toImage(pixelRatio: whole);
    final src = Rect.fromLTRB(area.left * whole, area.top * whole, area.right * whole, area.bottom * whole);
    final rec = ui.PictureRecorder();
    Canvas(rec).drawImageRect(full, src, Offset.zero & src.size, Paint());
    shot = await rec.endRecording().toImage(src.width.round().clamp(1, 1 << 14), src.height.round().clamp(1, 1 << 14));
  }
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final size = Size(shot.width.toDouble(), shot.height.toDouble());
  // Answers draw on the page colour; give the picture a solid background so it reads in any viewer.
  canvas.drawRect(Offset.zero & size, Paint()..color = background.withValues(alpha: 1));
  canvas.drawImage(shot, Offset.zero, Paint());
  final img = await rec.endRecording().toImage(shot.width, shot.height);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data?.buffer.asUint8List();
}

/// Phones: a drawer to type the question about a selection; it's asked in a new chat (a branch at that answer).
Future<void> showAskSheet(BuildContext context, NotebookStore store, ChatMessage answer,
    {String quote = '', ChatAttachment? image, Uint8List? preview}) {
  final input = TextEditingController();
  return showVSheet<void>(
    context,
    title: 'Ask about this',
    builder: (c) {
      final v = c.v;
      void send() {
        Navigator.pop(c);
        store.askInBranch(answer, input.text, quote: quote, image: image);
      }

      return Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + MediaQuery.of(c).viewInsets.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _Focus(quote: quote, preview: preview),
          const SizedBox(height: 12),
          TextField(
            controller: input,
            autofocus: true,
            minLines: 1,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            style: vText(16, 24, color: v.textStrong),
            onSubmitted: (_) => send(),
            decoration: InputDecoration(
              hintText: 'What do you want to know about it?',
              suffixIcon: IconButton(icon: Icon(Icons.arrow_upward_rounded, color: v.primary), onPressed: send),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            store.incognito ? 'Asked in this chat.' : 'Opens a new chat branched from this answer.',
            style: vText(12, 16, color: v.textMuted),
          ),
        ]),
      );
    },
  );
}

/// The selected text (as a quote) or the picture of the selected area.
class _Focus extends StatelessWidget {
  final String quote;
  final Uint8List? preview;
  final ChatAttachment? image;
  const _Focus({this.quote = '', this.preview, this.image});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (quote.isEmpty && preview == null && image == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.only(left: 12),
      decoration: BoxDecoration(border: Border(left: BorderSide(color: v.primary, width: 3))),
      child: quote.isNotEmpty
          ? Text(quote, maxLines: 4, overflow: TextOverflow.ellipsis, style: vText(14, 20, color: v.textMuted))
          : preview != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: Align(alignment: Alignment.centerLeft, child: Image.memory(preview!, fit: BoxFit.contain)),
                )
              : Row(children: [
                  Icon(Icons.image_outlined, size: 16, color: v.iconMuted),
                  const SizedBox(width: 6),
                  Text('The selected area', style: vText(14, 20, color: v.textMuted)),
                ]),
    );
  }
}

/// Desktop: the side chat about part of an answer, shown right under it.
class AsidePanel extends StatefulWidget {
  final AsideChat aside;
  final VoidCallback onClose;
  final Uint8List? preview;
  final void Function(Citation c)? onCitation;
  const AsidePanel({super.key, required this.aside, required this.onClose, this.preview, this.onCitation});

  @override
  State<AsidePanel> createState() => _AsidePanelState();
}

class _AsidePanelState extends State<AsidePanel> {
  final _input = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _send() {
    widget.aside.ask(_input.text);
    _input.clear();
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return ListenableBuilder(
      listenable: widget.aside,
      builder: (context, _) {
        final a = widget.aside;
        return Container(
          margin: const EdgeInsets.only(top: 8, bottom: 4),
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
          decoration: BoxDecoration(
            color: v.panel,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: v.outline),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.subdirectory_arrow_right_rounded, size: 18, color: v.iconMuted),
              const SizedBox(width: 8),
              Expanded(child: Text('Ask about this', style: vText(14, 20, weight: FontWeight.w500, color: v.textStrong))),
              IconButton(
                tooltip: 'Close',
                iconSize: 18,
                onPressed: widget.onClose,
                icon: Icon(Icons.close_rounded, color: v.iconMuted),
              ),
            ]),
            for (final m in a.messages)
              m.role == 'user'
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8, right: 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        if (m.summary != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: _Focus(quote: m.summary!),
                          ),
                        if (m.attachments.isNotEmpty && m.summary == null)
                          Padding(padding: const EdgeInsets.only(bottom: 4), child: _Focus(image: m.attachments.first)),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(color: v.tonal, borderRadius: BorderRadius.circular(20)),
                          child: Text(m.content, style: vText(15, 22, color: v.textStrong)),
                        ),
                      ]),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: 8, right: 8),
                      child: m.content.isEmpty && m.streaming
                          ? Row(children: [
                              ActivityGlyph(m.thinking.isNotEmpty ? Doing.thinking : Doing.reading,
                                  size: 18, color: v.link),
                              const SizedBox(width: 8),
                              Text('Thinking…', style: vText(14, 20, color: v.textMuted)),
                            ])
                          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              RichContent(
                                data: m.content,
                                citations: m.citations,
                                onCitation: widget.onCitation,
                                fontSize: 15,
                                lineHeight: 24,
                              ),
                              if (m.error != null)
                                Text(m.error!, style: vText(13, 18, color: v.error)),
                            ]),
                    ),
            if (a.quote.isNotEmpty || a.image != null) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _Focus(quote: a.quote, preview: widget.preview, image: a.image),
              ),
            ],
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.enter): _send,
                    const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
                  },
                  child: TextField(
                    controller: _input,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    style: vText(15, 22, color: v.textStrong),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: a.messages.isEmpty ? 'What do you want to know about it?' : 'Ask a follow-up',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 36,
                height: 36,
                child: IconButton.filled(
                  style: IconButton.styleFrom(backgroundColor: v.primary, foregroundColor: Colors.white),
                  onPressed: a.responding ? a.stop : _send,
                  icon: Icon(a.responding ? Icons.stop_rounded : Icons.arrow_upward_rounded, size: 18),
                ),
              ),
            ]),
          ]),
        );
      },
    );
  }
}
