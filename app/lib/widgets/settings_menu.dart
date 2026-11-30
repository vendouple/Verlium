import 'package:flutter/material.dart';

import '../main.dart';
import '../screens/memory_screen.dart';
import '../screens/models_screen.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'chat_tools_settings.dart';
import 'common.dart';
import 'notice_host.dart';
import 'server_settings.dart';
import 'whats_new.dart';

/// Settings > Check for updates: the app only (the server is checked from Server & updates).
Future<void> checkAppUpdates(BuildContext context) async {
  toast(context, 'Checking for app updates…');
  final ok = await Updates.I.checkApp();
  final u = Updates.I;
  if (!context.mounted) return;
  if (!ok) {
    toast(context, "Couldn't reach GitHub to check for updates.", level: 'error');
  } else if (u.appAvailable) {
    showAppUpdate(context);
  } else {
    toast(context, '$appTitle is up to date.', level: 'success');
  }
}

void _open(BuildContext context, String v) {
  switch (v) {
    case 'models':
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen()));
    case 'memory':
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MemoryScreen()));
    case 'tools':
      showChatToolsSettings(context);
    case 'server':
      showServerSettings(context);
    case 'updates':
      checkAppUpdates(context);
    case 'changelog':
      showChangelog(context);
  }
}

/// The ⚙ menu as a bottom sheet (phones, and the notebook drawer's Settings row).
Future<void> showSettingsSheet(BuildContext context) async {
  final v = await showVSheet<String>(context, builder: (_) => const _SettingsSheet());
  if (v != null && context.mounted) _open(context, v);
}

/// ⚙ menu (UI-SPEC §3.1, Verlium version). A popup menu on desktop, a bottom sheet on phones.
class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key});

  @override
  Widget build(BuildContext context) {
    if (isPhone(context)) {
      return IconButton(
        tooltip: 'Settings',
        icon: Icon(Icons.settings_outlined, color: context.v.iconMuted),
        onPressed: () => showSettingsSheet(context),
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Settings',
      constraints: const BoxConstraints(minWidth: 280),
      icon: Icon(Icons.settings_outlined, color: context.v.iconMuted),
      onSelected: (v) => _open(context, v),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'models', child: MenuRow(Icons.tune_rounded, 'Models & providers')),
        const PopupMenuItem(value: 'memory', child: MenuRow(Icons.person_outline, 'Personalisation')),
        const PopupMenuItem(value: 'tools', child: MenuRow(Icons.auto_awesome_outlined, 'Chat tools')),
        const PopupMenuDivider(),
        const _ThemeEntry(),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'server', child: MenuRow(Icons.dns_outlined, 'Server & updates')),
        PopupMenuItem(
          value: 'updates',
          child: MenuRow(Icons.system_update_alt_rounded, 'Check for updates', trailing: appVersion),
        ),
        const PopupMenuItem(value: 'changelog', child: MenuRow(Icons.history_rounded, "What's new")),
      ],
    );
  }
}

class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet();

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    Widget item(String value, IconData icon, String label, {String? sub}) => ListTile(
          leading: Icon(icon, color: v.iconMuted),
          title: Text(label, style: vText(16, 22, color: v.textStrong)),
          subtitle: sub == null ? null : Text(sub, style: vText(13, 18, color: v.textMuted)),
          onTap: () => Navigator.pop(context, value),
        );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      item('models', Icons.tune_rounded, 'Models & providers'),
      item('memory', Icons.person_outline, 'Personalisation'),
      item('tools', Icons.auto_awesome_outlined, 'Chat tools', sub: 'Studio and to-do suggestions'),
      const _ThemeEntry(sheet: true),
      Divider(height: 16, color: v.hairline),
      item('server', Icons.dns_outlined, 'Server & updates'),
      item('updates', Icons.system_update_alt_rounded, 'Check for updates', sub: appTitle),
      item('changelog', Icons.history_rounded, "What's new"),
    ]);
  }
}

/// "Theme  [Dark ▾]": one row with a dropdown instead of three menu items.
class _ThemeEntry extends PopupMenuEntry<String> {
  final bool sheet;
  const _ThemeEntry({this.sheet = false});

  @override
  double get height => 48;

  @override
  bool represents(String? value) => false;

  @override
  State<_ThemeEntry> createState() => _ThemeEntryState();
}

class _ThemeEntryState extends State<_ThemeEntry> {
  static const _labels = {ThemeMode.light: 'Light', ThemeMode.dark: 'Dark', ThemeMode.system: 'Device'};
  static const _icons = {
    ThemeMode.light: Icons.light_mode_outlined,
    ThemeMode.dark: Icons.dark_mode_outlined,
    ThemeMode.system: Icons.devices_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (context, mode, _) => Padding(
        padding: EdgeInsets.symmetric(horizontal: widget.sheet ? 16 : 12),
        child: SizedBox(
          height: 48,
          child: Row(children: [
            Icon(_icons[mode], size: 20, color: v.iconMuted),
            const SizedBox(width: 12),
            Expanded(child: Text('Theme', style: vText(14, 20), overflow: TextOverflow.ellipsis)),
            DropdownButton<ThemeMode>(
              value: mode,
              underline: const SizedBox.shrink(),
              borderRadius: BorderRadius.circular(12),
              isDense: true,
              style: vText(14, 20, color: v.textStrong),
              onChanged: (m) => themeMode.value = m ?? mode,
              items: [
                for (final m in const [ThemeMode.light, ThemeMode.dark, ThemeMode.system])
                  DropdownMenuItem(value: m, child: Text(_labels[m]!)),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
