import 'package:flutter/material.dart';

import '../api/models.dart';
import '../screens/planner_screen.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'activity_panel.dart';
import 'add_sources_dialog.dart';
import 'common.dart';
import 'configure_chat_dialog.dart';
import 'logo.dart';
import 'notebook_icon.dart';
import 'settings_menu.dart';

/// Phones: the notebook's one top bar. ☰ opens [NotebookDrawer] (chats, sources, studio, settings);
/// on Sources or Studio it becomes ← back to the chat. Chat actions (incognito, new chat) sit on the right.
class PhoneTopBar extends StatelessWidget {
  final NotebookStore store;
  final TabController tabs;
  final VoidCallback onMenu;
  const PhoneTopBar({super.key, required this.store, required this.tabs, required this.onMenu});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return AnimatedBuilder(
      animation: Listenable.merge([store, tabs]),
      builder: (context, _) {
        final tab = tabs.index;
        final nb = store.notebook;
        final thread = store.threads.where((t) => t.id == store.threadId).firstOrNull;
        final selected = store.selectedSources.length;
        final sub = switch (tab) {
          0 => 'Sources · $selected of ${store.sources.length} selected',
          2 => 'Studio',
          _ => store.incognito ? 'Incognito chat' : (thread?.title ?? 'New chat'),
        };
        return SizedBox(
          height: 56,
          child: Row(children: [
            const SizedBox(width: 4),
            if (tab == 1)
              IconButton(tooltip: 'Chats and notebook', onPressed: onMenu, icon: const Icon(Icons.menu_rounded))
            else
              IconButton(
                tooltip: 'Back to chat',
                onPressed: () => tabs.animateTo(1),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: tab == 1 ? onMenu : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(nb?.title ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: vText(16, 22, weight: FontWeight.w600, color: v.textTitle)),
                      Row(children: [
                        if (tab == 1 && store.incognito) ...[
                          Icon(Icons.visibility_off_outlined, size: 13, color: v.textMuted),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(sub,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(13, 18, color: v.textMuted)),
                        ),
                      ]),
                    ],
                  ),
                ),
              ),
            ),
            const ActivityButton(),
            if (tab == 0)
              IconButton(
                tooltip: 'Add sources',
                onPressed: () => showAddSources(context, store),
                icon: const Icon(Icons.add_rounded),
              ),
            if (tab == 1) ...[
              IconButton(
                tooltip: store.incognito ? 'Leave incognito' : 'Incognito chat',
                isSelected: store.incognito,
                style: IconButton.styleFrom(
                  backgroundColor: store.incognito ? v.tonal : null,
                ),
                onPressed: () => store.setIncognito(!store.incognito),
                icon: Icon(Icons.visibility_off_outlined, color: store.incognito ? v.textTitle : v.iconMuted),
              ),
              IconButton(
                tooltip: 'New chat',
                onPressed: store.messages.isEmpty && !store.incognito ? null : () => store.newChat(),
                icon: Icon(Icons.edit_square, color: v.iconMuted, size: 22),
              ),
            ],
            const SizedBox(width: 4),
          ]),
        );
      },
    );
  }
}

/// Phones: the left drawer, as in other chat apps. Notebook at the top, then new chat, where to go
/// (sources, studio, planner), the chat history, and settings at the bottom.
class NotebookDrawer extends StatefulWidget {
  final NotebookStore store;
  final TabController tabs;
  final VoidCallback onRename;
  const NotebookDrawer({super.key, required this.store, required this.tabs, required this.onRename});

  @override
  State<NotebookDrawer> createState() => _NotebookDrawerState();
}

class _NotebookDrawerState extends State<NotebookDrawer> {
  NotebookStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    store.refreshThreads();
  }

  void _close() => Navigator.of(context).pop();

  void _go(int tab) {
    _close();
    widget.tabs.animateTo(tab);
  }

  Future<void> _threadMenu(ChatThread t) async {
    final a = await showVSheet<String>(
      context,
      title: t.title,
      builder: (c) => Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.edit_outlined),
          title: const Text('Rename'),
          onTap: () => Navigator.pop(c, 'rename'),
        ),
        ListTile(
          leading: Icon(Icons.delete_outline, color: c.v.error),
          title: Text('Delete', style: TextStyle(color: c.v.error)),
          onTap: () => Navigator.pop(c, 'delete'),
        ),
      ]),
    );
    if (!mounted) return;
    if (a == 'rename') {
      final name = await promptText(context, title: 'Rename chat', initial: t.title);
      if (name != null && name.trim().isNotEmpty) store.renameThread(t, name.trim());
    } else if (a == 'delete') {
      store.deleteThread(t);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final w = MediaQuery.sizeOf(context).width;
    return Drawer(
      width: (w * .86).clamp(0, 360),
      backgroundColor: v.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(24))),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final nb = store.notebook;
            Widget nav(IconData icon, String label, VoidCallback onTap, {String? trailing, bool on = false}) => ListTile(
                  dense: false,
                  visualDensity: VisualDensity.standard,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  selected: on,
                  selectedTileColor: v.tonal,
                  leading: Icon(icon, color: v.iconMuted),
                  title: Text(label, style: vText(15, 22, color: v.textStrong)),
                  trailing: trailing == null ? null : Text(trailing, style: vText(13, 18, color: v.textMuted)),
                  onTap: onTap,
                );
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Row(children: [
                  IconButton(
                    tooltip: 'All notebooks',
                    onPressed: () {
                      _close();
                      Navigator.of(context).maybePop();
                    },
                    icon: const VerliumLogo(size: 30),
                  ),
                  if (nb != null) ...[
                    NotebookIcon(nb, size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          _close();
                          widget.onRename();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                          child: Text(nb.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: vText(17, 24, weight: FontWeight.w600, color: v.textTitle)),
                        ),
                      ),
                    ),
                  ],
                ]),
              ),
              Expanded(
                child: ListView(padding: const EdgeInsets.symmetric(horizontal: 8), children: [
                  nav(Icons.edit_square, 'New chat', () {
                    _close();
                    store.newChat();
                  }),
                  nav(Icons.visibility_off_outlined, store.incognito ? 'Leave incognito' : 'Incognito chat', () {
                    _close();
                    store.setIncognito(!store.incognito);
                  }, on: store.incognito),
                  nav(Icons.description_outlined, 'Sources', () => _go(0),
                      trailing: '${store.selectedSources.length}/${store.sources.length}'),
                  nav(Icons.auto_awesome_outlined, 'Studio', () => _go(2)),
                  nav(Icons.checklist_rounded, 'Planner', () {
                    _close();
                    if (nb != null) {
                      Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => PlannerScreen(initialCourse: nb.id)));
                    }
                  }),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                    child: Text('Chats', style: vText(13, 18, weight: FontWeight.w600, color: v.textMuted)),
                  ),
                  if (store.threads.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text('No saved chats yet', style: vText(14, 20, color: v.textMuted)),
                    ),
                  for (final t in store.threads)
                    ListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      selected: t.id == store.threadId && !store.incognito,
                      selectedTileColor: v.tonal,
                      title: Text(t.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(15, 22, color: v.textStrong)),
                      subtitle: Text(relTime(t.updatedAt), style: vText(12, 16, color: v.textMuted)),
                      onTap: () {
                        _close();
                        store.openThread(t.id);
                      },
                      onLongPress: () => _threadMenu(t),
                      trailing: IconButton(
                        tooltip: 'Chat options',
                        icon: Icon(Icons.more_horiz, color: v.iconMuted),
                        onPressed: () => _threadMenu(t),
                      ),
                    ),
                ]),
              ),
              Divider(height: 1, color: v.hairline),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Row(children: [
                  Expanded(
                    child: nav(Icons.tune_rounded, 'Configure chat', () {
                      _close();
                      showConfigureChat(context, store);
                    }),
                  ),
                  IconButton(
                    tooltip: 'Settings',
                    onPressed: () {
                      _close();
                      showSettingsSheet(context);
                    },
                    icon: Icon(Icons.settings_outlined, color: v.iconMuted),
                  ),
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }
}
