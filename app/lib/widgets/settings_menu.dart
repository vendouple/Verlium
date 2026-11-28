import 'package:flutter/material.dart';

import '../api/api.dart';
import '../main.dart';
import '../screens/connect_screen.dart';
import '../screens/memory_screen.dart';
import '../screens/models_screen.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'common.dart';

/// ⚙ menu (UI-SPEC §3.1, Verlium version).
class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Settings',
        icon: Icon(Icons.settings_outlined, color: context.v.iconMuted),
        onSelected: (v) async {
          switch (v) {
            case 'models':
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ModelsScreen()));
            case 'memory':
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MemoryScreen()));
            case 'light':
              themeMode.value = ThemeMode.light;
            case 'dark':
              themeMode.value = ThemeMode.dark;
            case 'system':
              themeMode.value = ThemeMode.system;
            case 'updates':
              await Updates.I.check(force: true);
              final u = Updates.I;
              if (context.mounted) {
                toast(
                    context,
                    [
                      u.appAvailable ? 'App build ${u.app!.build} is available' : 'App is up to date (build $appBuild)',
                      if (u.server != null)
                        u.server!.available ? 'server update available' : 'server is up to date',
                    ].join('; '));
              }
            case 'server':
              await Api.I.signOut();
              if (context.mounted) {
                Navigator.of(context).pushAndRemoveUntil(
                    MaterialPageRoute(builder: (_) => const ConnectScreen()), (_) => false);
              }
          }
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'models', child: MenuRow(Icons.tune_rounded, 'Models & providers')),
          const PopupMenuItem(value: 'memory', child: MenuRow(Icons.person_outline, 'Personalisation')),
          const PopupMenuDivider(),
          PopupMenuItem(
              value: 'light',
              child: MenuRow(themeMode.value == ThemeMode.light ? Icons.check : Icons.light_mode_outlined, 'Light')),
          PopupMenuItem(
              value: 'dark',
              child: MenuRow(themeMode.value == ThemeMode.dark ? Icons.check : Icons.dark_mode_outlined, 'Dark')),
          PopupMenuItem(
              value: 'system',
              child: MenuRow(themeMode.value == ThemeMode.system ? Icons.check : Icons.devices_outlined, 'Device')),
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'updates', child: MenuRow(Icons.system_update_alt_rounded, 'Check for updates')),
          const PopupMenuItem(value: 'server', child: MenuRow(Icons.dns_outlined, 'Change server')),
        ],
      );
}
