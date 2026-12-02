import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/api.dart';
import 'screens/connect_screen.dart';
import 'screens/home_screen.dart';
import 'theme.dart';
import 'widgets/activity_panel.dart';
import 'widgets/splash.dart';

final themeMode = ValueNotifier<ThemeMode>(ThemeMode.dark);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  themeMode.value = ThemeMode.values.byName(prefs.getString('theme') ?? 'dark');
  themeMode.addListener(() => prefs.setString('theme', themeMode.value.name));
  runApp(const VerliumApp());
}

class VerliumApp extends StatefulWidget {
  const VerliumApp({super.key});

  @override
  State<VerliumApp> createState() => _VerliumAppState();
}

class _VerliumAppState extends State<VerliumApp> {
  // Start-up work shown behind the splash: the server address and the sign-in token (secure storage is slow
  // on some phones).
  final Future<void> _boot = Api.I.load();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'Verlium',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: mode,
        // The splash covers the whole window until start-up is done; then the shell (with its own Overlay, so its
        // tooltips work outside the Navigator) and the first screen are built under it.
        builder: (context, child) => SplashGate(
          boot: _boot,
          builder: (_) => Overlay(initialEntries: [
            OverlayEntry(builder: (_) => ActivityShell(child: child ?? const SizedBox())),
          ]),
        ),
        // Built only once the splash's start-up work has loaded the server address and token.
        home: Builder(builder: (_) => Api.I.configured ? const HomeScreen() : const ConnectScreen()),
      ),
    );
  }
}
