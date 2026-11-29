import 'package:flutter/material.dart';

import '../main.dart';
import '../screens/memory_screen.dart';
import '../screens/models_screen.dart';
import '../theme.dart';
import 'common.dart';
import 'server_settings.dart';

/// ⚙ menu (UI-SPEC §3.1, Verlium version).
class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Settings',
        constraints: const BoxConstraints(minWidth: 280),
        icon: Icon(Icons.settings_outlined, color: context.v.iconMuted),
        onSelected: (v) {
          switch (v) {
            case 'models':
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen()));
            case 'memory':
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MemoryScreen()));
            case 'server':
              showServerSettings(context);
            case 'changelog':
              showChangelog(context);
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'models', child: MenuRow(Icons.tune_rounded, 'Models & providers')),
          const PopupMenuItem(value: 'memory', child: MenuRow(Icons.person_outline, 'Personalisation')),
          const PopupMenuDivider(),
          const _ThemeEntry(),
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'server', child: MenuRow(Icons.dns_outlined, 'Server & updates')),
          const PopupMenuItem(value: 'changelog', child: MenuRow(Icons.history_rounded, "What's new")),
        ],
      );
}

/// "Theme  [Dark ▾]": one row with a dropdown instead of three menu items.
class _ThemeEntry extends PopupMenuEntry<String> {
  const _ThemeEntry();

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
        padding: const EdgeInsets.symmetric(horizontal: 12),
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
