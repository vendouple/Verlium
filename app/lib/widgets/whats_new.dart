import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/compat.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'common.dart';
import 'markdown.dart';
import 'notice_host.dart';

const changelogUrl = 'https://raw.githubusercontent.com/vendouple/Verlium/main/CHANGELOG.md';
const releasesUrl = 'https://github.com/vendouple/Verlium/releases';

/// One "## X.Y.Z" section of CHANGELOG.md.
class ChangelogEntry {
  final String version, body;
  const ChangelogEntry(this.version, this.body);
}

/// CHANGELOG.md → its version sections, newest first (the file's order). Text before the first "## " is dropped.
List<ChangelogEntry> parseChangelog(String md) {
  final out = <ChangelogEntry>[];
  final heads = RegExp(r'^## +(.+?)\s*$', multiLine: true).allMatches(md).toList();
  for (var i = 0; i < heads.length; i++) {
    final end = i + 1 < heads.length ? heads[i + 1].start : md.length;
    out.add(ChangelogEntry(heads[i][1]!, md.substring(heads[i].end, end).trim()));
  }
  return out;
}

/// The sections newer than [have] and up to [upTo] (both X.Y.Z): what an update brings.
List<ChangelogEntry> changesBetween(List<ChangelogEntry> all, String? have, String? upTo) => [
      for (final e in all)
        if ((have == null || compareVersions(e.version, have) > 0) &&
            (upTo == null || compareVersions(e.version, upTo) <= 0))
          e
    ];

Future<List<ChangelogEntry>>? _cache;

/// CHANGELOG.md from GitHub's main branch, so it also shows what an available update brings. Cached per run.
Future<List<ChangelogEntry>> loadChangelog() => _cache ??= () async {
      final r = await http.get(Uri.parse(changelogUrl)).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) {
        _cache = null;
        throw Exception('GitHub returned ${r.statusCode}');
      }
      return parseChangelog(r.body);
    }();

/// A popup (dialog) on desktop and a drawer (bottom sheet that grows to full screen as you scroll) on phones.
/// [builder] gets the scroll controller to put on its main list, and whether it is in a drawer.
Future<T?> showAdaptivePanel<T>(
  BuildContext context, {
  required Widget Function(BuildContext context, ScrollController scroll, AdaptivePanelController panel) builder,
}) {
  final v = context.v;
  if (isPhone(context)) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: v.panel,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
      builder: (c) {
        final sheet = DraggableScrollableController();
        return DraggableScrollableSheet(
          controller: sheet,
          expand: false,
          initialChildSize: .62,
          minChildSize: .35,
          maxChildSize: 1,
          snap: true,
          snapSizes: const [.62],
          builder: (c, scroll) => builder(c, scroll, AdaptivePanelController._sheet(sheet)),
        );
      },
    );
  }
  return showDialog<T>(
    context: context,
    builder: (c) => _GrowingDialog(builder: builder),
  );
}

/// Lets the content ask its container to go full screen (the drawer to the top, the dialog to the window size),
/// e.g. when the user opens past versions.
class AdaptivePanelController {
  final DraggableScrollableController? _drawer;
  final ValueNotifier<bool>? _expanded;
  AdaptivePanelController._sheet(DraggableScrollableController c)
      : _drawer = c,
        _expanded = null;
  AdaptivePanelController._dialog(ValueNotifier<bool> e)
      : _drawer = null,
        _expanded = e;

  bool get isDrawer => _drawer != null;

  void expand() {
    final d = _drawer;
    if (d != null && d.isAttached && d.size < .99) {
      d.animateTo(1, duration: const Duration(milliseconds: 450), curve: Curves.easeOutBack);
    }
    _expanded?.value = true;
  }
}

class _GrowingDialog extends StatefulWidget {
  final Widget Function(BuildContext context, ScrollController scroll, AdaptivePanelController panel) builder;
  const _GrowingDialog({required this.builder});

  @override
  State<_GrowingDialog> createState() => _GrowingDialogState();
}

class _GrowingDialogState extends State<_GrowingDialog> {
  final _expanded = ValueNotifier(false);
  final _scroll = ScrollController();
  late final _panel = AdaptivePanelController._dialog(_expanded);

  @override
  void dispose() {
    _expanded.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return ValueListenableBuilder<bool>(
      valueListenable: _expanded,
      builder: (context, full, child) => Dialog(
        insetPadding: EdgeInsets.all(full ? 24 : 40),
        clipBehavior: Clip.antiAlias,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          width: full ? size.width - 48 : 640,
          height: full ? size.height - 48 : (size.height - 80).clamp(320, 620),
          child: child,
        ),
      ),
      child: widget.builder(context, _scroll, _panel),
    );
  }
}

/// Settings > What's new, the Server dialog's Changelog, and an update's "What's new".
Future<void> showChangelog(BuildContext context) =>
    showAdaptivePanel(context, builder: (c, scroll, panel) => ChangelogView(scroll: scroll, panel: panel));

/// The changelog: the newest version (or the ones an update brings) open, past versions below, each one a
/// card that opens on tap. Scrolling down to them, or opening one, takes the panel full screen.
class ChangelogView extends StatefulWidget {
  final ScrollController scroll;
  final AdaptivePanelController panel;

  /// Shown above the notes (an update's title, version and button).
  final Widget? header;

  /// The versions to show open; by default the newest one.
  final bool Function(ChangelogEntry e)? highlight;

  /// For tests: skips the download.
  final Future<List<ChangelogEntry>>? entries;
  const ChangelogView({super.key, required this.scroll, required this.panel, this.header, this.highlight, this.entries});

  @override
  State<ChangelogView> createState() => _ChangelogViewState();
}

class _ChangelogViewState extends State<ChangelogView> {
  late final Future<List<ChangelogEntry>> _entries = widget.entries ?? loadChangelog();
  final _open = <String>{};
  final _pastKey = GlobalKey();
  bool _expandedOnce = false;

  @override
  void initState() {
    super.initState();
    widget.scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_onScroll);
    super.dispose();
  }

  /// Once the "Past versions" heading scrolls up into the top half, go full screen.
  void _onScroll() {
    if (_expandedOnce || !widget.scroll.hasClients) return;
    final ctx = _pastKey.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final y = box.localToGlobal(Offset.zero).dy;
    if (y < MediaQuery.sizeOf(context).height * .55) {
      _expandedOnce = true;
      widget.panel.expand();
    }
  }

  void _toggle(String version) {
    setState(() => _open.contains(version) ? _open.remove(version) : _open.add(version));
    if (!_expandedOnce) {
      _expandedOnce = true;
      widget.panel.expand();
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return FutureBuilder<List<ChangelogEntry>>(
      future: _entries,
      builder: (context, snap) {
        final all = snap.data ?? const <ChangelogEntry>[];
        final isNew = widget.highlight ?? (ChangelogEntry e) => all.isNotEmpty && identical(e, all.first);
        final fresh = [for (final e in all) if (isNew(e)) e];
        final past = [for (final e in all) if (!isNew(e)) e];
        return CustomScrollView(controller: widget.scroll, slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(24, widget.panel.isDrawer ? 0 : 24, 24, 8),
            sliver: SliverList.list(children: [
              widget.header ?? const _Title(),
              const SizedBox(height: 16),
              if (snap.hasError)
                _Message(
                  icon: Icons.cloud_off_rounded,
                  text: "Couldn't load the changelog (${snap.error}).",
                )
              else if (!snap.hasData)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (fresh.isEmpty && widget.header != null)
                const _Message(icon: Icons.notes_rounded, text: 'No notes for this update yet.'),
              for (final e in fresh) _VersionCard(entry: e, open: true, latest: true),
            ]),
          ),
          if (past.isNotEmpty) ...[
            SliverToBoxAdapter(
              key: _pastKey,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 16, 24, 8),
                child: Row(children: [
                  Icon(Icons.history_rounded, size: 18, color: v.textMuted),
                  const SizedBox(width: 8),
                  Text('Past versions', style: vText(14, 20, weight: FontWeight.w600, color: v.textMuted)),
                ]),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              sliver: SliverList.builder(
                itemCount: past.length,
                itemBuilder: (c, i) => _VersionCard(
                  entry: past[i],
                  open: _open.contains(past[i].version),
                  onTap: () => _toggle(past[i].version),
                ),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Center(
                child: TextButton.icon(
                  onPressed: () => launchUrl(Uri.parse(releasesUrl), mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('All releases on GitHub'),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }
}

class _Title extends StatelessWidget {
  const _Title();

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Row(children: [
      ExpressiveBadge(icon: Icons.auto_awesome_rounded, color: v.primary),
      const SizedBox(width: 16),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("What's new", style: vDisplay(28, 34, color: v.textTitle)),
          Text(appTitle, style: vText(13, 18, color: v.textMuted)),
        ]),
      ),
      if (!isPhone(context))
        IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
    ]);
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Message({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Column(children: [
          Icon(icon, size: 32, color: context.v.textMuted),
          const SizedBox(height: 8),
          Text(text, textAlign: TextAlign.center, style: vText(14, 20, color: context.v.textMuted)),
        ]),
      );
}

class _VersionCard extends StatelessWidget {
  final ChangelogEntry entry;
  final bool open, latest;
  final VoidCallback? onTap;
  const _VersionCard({required this.entry, required this.open, this.latest = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final radius = BorderRadius.circular(open ? 28 : 20);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(color: latest ? v.sourceGuide : v.tonal, borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
                child: Row(children: [
                  Text(entry.version, style: vDisplay(latest ? 22 : 18, 28, color: v.textTitle)),
                  if (latest) ...[
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                      decoration: BoxDecoration(color: v.primary, borderRadius: BorderRadius.circular(999)),
                      child: Text('New', style: vText(12, 16, weight: FontWeight.w600, color: Colors.white)),
                    ),
                  ],
                  const Spacer(),
                  if (onTap != null)
                    AnimatedRotation(
                      turns: open ? .5 : 0,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutBack,
                      child: Icon(Icons.expand_more_rounded, color: v.iconMuted),
                    ),
                ]),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: open
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                      child: VMarkdown(data: entry.body, fontSize: 14, lineHeight: 22),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ]),
        ),
      ),
    );
  }
}

// ---- updates ------------------------------------------------------------------------------------------------

/// A new app build: what it brings and the install button, as a popup (desktop) or drawer (phone).
Future<void> showAppUpdate(BuildContext context) {
  final rel = Updates.I.app;
  if (rel == null) return Future.value();
  final android = Theme.of(context).platform == TargetPlatform.android;
  return showAdaptivePanel(
    context,
    builder: (c, scroll, panel) => ChangelogView(
      scroll: scroll,
      panel: panel,
      highlight: (e) => changesBetween([e], appVersion, rel.version).isNotEmpty,
      header: ListenableBuilder(
        listenable: Updates.I,
        builder: (c, _) => _UpdateHeader(
          icon: Icons.system_update_alt_rounded,
          title: 'Verlium ${rel.label} is here',
          subtitle: 'You have $appVersion. Here is what changes.',
          busy: Updates.I.installing,
          busyLabel: 'Downloading and installing…',
          action: android ? 'Download' : 'Update and restart',
          onAction: Updates.I.installApp,
          error: Updates.I.error,
        ),
      ),
    ),
  );
}

/// A server update: the commits waiting on GitHub, the changelog since the server's version and the button.
Future<void> showServerUpdate(BuildContext context) {
  final s = Updates.I.server;
  if (s == null) return Future.value();
  return showAdaptivePanel(
    context,
    builder: (c, scroll, panel) => ChangelogView(
      scroll: scroll,
      panel: panel,
      highlight: (e) => changesBetween([e], s.version, null).isNotEmpty,
      header: ListenableBuilder(
        listenable: Updates.I,
        builder: (c, _) {
          final u = Updates.I;
          return _UpdateHeader(
            icon: Icons.dns_rounded,
            title: 'Server update available',
            subtitle: [
              'Server ${s.version ?? ''}'.trim(),
              '${s.behind} new change${s.behind == 1 ? '' : 's'} on GitHub'
                  '${s.latestMessage != null ? ': "${s.latestMessage}"' : ''}.',
              if (s.updatable) 'The VPS pulls the code, installs it and restarts: chats pause for about a minute.'
              else s.note ?? 'Update it on the VPS with infra/deploy.sh.',
            ].join(' · '),
            busy: u.serverUpdating,
            busyLabel: 'Updating; the server restarts and is back in about a minute…',
            action: s.updatable ? 'Update server' : null,
            onAction: () async {
              await u.updateServer();
              await Compat.I.check();
              if (c.mounted) toast(c, u.error ?? 'Server updated', level: u.error == null ? 'success' : 'error');
            },
            error: u.error,
          );
        },
      ),
    ),
  );
}

class _UpdateHeader extends StatelessWidget {
  final IconData icon;
  final String title, subtitle, busyLabel;
  final String? action, error;
  final bool busy;
  final VoidCallback? onAction;
  const _UpdateHeader({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.busy,
    required this.busyLabel,
    required this.action,
    required this.onAction,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ExpressiveBadge(icon: icon, color: v.primary),
        const Spacer(),
        if (!isPhone(context))
          IconButton(tooltip: 'Close', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
      ]),
      const SizedBox(height: 16),
      Text(title, style: vDisplay(30, 36, color: v.textTitle)),
      const SizedBox(height: 6),
      Text(subtitle, style: vText(14, 20, color: v.text)),
      const SizedBox(height: 20),
      if (busy)
        Row(children: [
          const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 12),
          Expanded(child: Text(busyLabel, style: vText(14, 20, color: v.textMuted))),
        ])
      else
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (action != null)
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 52), padding: const EdgeInsets.symmetric(horizontal: 24)),
              onPressed: onAction,
              icon: const Icon(Icons.download_rounded),
              label: Text(action!),
            ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
        ]),
      if (error != null) ...[
        const SizedBox(height: 8),
        Text(error!, style: vText(13, 18, color: v.error)),
      ],
    ]);
  }
}

/// Opens the update popup/drawer once per new version on its own (startup check), so an update isn't missed.
/// The home-screen cards stay for later.
Future<void> promptUpdatesOnce(BuildContext context) async {
  final u = Updates.I;
  final prefs = await SharedPreferences.getInstance();
  if (!context.mounted) return;
  if (u.appAvailable) {
    final key = 'update_prompted_app_${u.app!.version}';
    if (prefs.getBool(key) != true) {
      await prefs.setBool(key, true);
      if (context.mounted) await showAppUpdate(context);
      return;
    }
  }
  final s = u.server;
  if (s != null && s.available && s.updatable && s.latest != null) {
    final key = 'update_prompted_server_${s.latest}';
    if (prefs.getBool(key) != true) {
      await prefs.setBool(key, true);
      if (context.mounted) await showServerUpdate(context);
    }
  }
}
