import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../api/api.dart';
import '../screens/connect_screen.dart';
import '../screens/home_screen.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'common.dart';
import 'markdown.dart';

const _changelogUrl = 'https://raw.githubusercontent.com/vendouple/Verlium/main/CHANGELOG.md';
const _releasesUrl = 'https://github.com/vendouple/Verlium/releases';

Future<void> showServerSettings(BuildContext context) =>
    showDialog(context: context, builder: (_) => const ServerSettingsDialog());

Future<void> showChangelog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const ChangelogDialog());

/// Server address, connection status, app and server updates, and the changelog, in one place.
class ServerSettingsDialog extends StatefulWidget {
  const ServerSettingsDialog({super.key});

  @override
  State<ServerSettingsDialog> createState() => _ServerSettingsDialogState();
}

class _ServerSettingsDialogState extends State<ServerSettingsDialog> {
  late final _url = TextEditingController(text: Api.I.baseUrl);
  final _token = TextEditingController();
  String? _status, _error, _checkResult;
  bool _saving = false, _checking = false;

  @override
  void initState() {
    super.initState();
    _ping();
  }

  Future<void> _ping() async {
    try {
      final h = await Api.I.health();
      final commit = h['commit']?.toString();
      if (mounted) {
        setState(
          () => _status =
              'Connected · server ${h['version'] ?? ''}'
              '${commit != null && commit.length >= 7 ? ' (${commit.substring(0, 7)})' : ''}',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Not reachable: $e');
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final ok = await Api.I.switchServer(_url.text, token: _token.text.trim().isEmpty ? null : _token.text);
    if (!mounted) return;
    if (ok != null) {
      setState(() {
        _saving = false;
        _error = 'Could not connect: $ok';
      });
      return;
    }
    // Everything on screen came from the old server: start again from the notebook list.
    Navigator.of(context).pop();
    Navigator.of(
      context,
      rootNavigator: true,
    ).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const HomeScreen()), (_) => false);
    Updates.I.check(force: true);
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _checkResult = null;
    });
    await Updates.I.check(force: true);
    final u = Updates.I;
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checkResult = [
        u.appAvailable ? 'App ${u.app!.version} (build ${u.app!.build}) is available.' : 'The app is up to date.',
        if (u.server == null)
          "Couldn't check the server."
        else
          u.server!.available
              ? 'Server: ${u.server!.behind} new change${u.server!.behind == 1 ? '' : 's'} on GitHub.'
              : 'The server is up to date.',
      ].join(' ');
    });
  }

  Future<void> _signOut() async {
    if (!await confirm(
      context,
      title: 'Sign out of this server?',
      body: 'The app forgets the access token. Your notebooks, keys and models stay on the server.',
      action: 'Sign out',
    )) {
      return;
    }
    await Api.I.signOut();
    if (!mounted) return;
    Navigator.of(
      context,
      rootNavigator: true,
    ).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const ConnectScreen()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    Widget heading(String t) => Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Text(
        t,
        style: vText(14, 20, weight: FontWeight.w600, color: v.textTitle),
      ),
    );
    return AlertDialog(
      title: const Text('Server & updates'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: ListenableBuilder(
            listenable: Updates.I,
            builder: (context, _) {
              final u = Updates.I;
              final server = u.server;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  heading('Server'),
                  TextField(
                    controller: _url,
                    decoration: const InputDecoration(labelText: 'Server URL'),
                    keyboardType: TextInputType.url,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _token,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Access token',
                      hintText: 'Leave blank to keep the current one',
                    ),
                    onSubmitted: (_) => _save(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        _status?.startsWith('Connected') == true ? Icons.check_circle_outline : Icons.info_outline,
                        size: 16,
                        color: _status?.startsWith('Connected') == true ? v.success : v.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(_status ?? 'Checking…', style: vText(12, 16, color: v.textMuted)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Your API keys, models and notebooks are stored on the server, so any device you connect '
                    'gets them automatically.',
                    style: vText(12, 16, color: v.textMuted),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(_error!, style: vText(13, 18, color: v.error)),
                  ],
                  const SizedBox(height: 12),
                  OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    overflowAlignment: OverflowBarAlignment.end,
                    overflowSpacing: 8,
                    children: [
                      TextButton(onPressed: _signOut, child: const Text('Sign out')),
                      FilledButton(
                        onPressed: _saving ? null : _save,
                        child: _saving
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Save and reconnect'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Divider(height: 1, color: v.hairline),
                  const SizedBox(height: 8),
                  heading('Updates'),
                  Text(
                    'Verlium $appVersion${appBuild > 0 ? ' (build $appBuild)' : ' (local build)'}',
                    style: vText(14, 20, color: v.textStrong),
                  ),
                  if (_checkResult != null) ...[
                    const SizedBox(height: 6),
                    Text(_checkResult!, style: vText(13, 18, color: v.textMuted)),
                  ],
                  if (u.error != null) ...[
                    const SizedBox(height: 6),
                    Text(u.error!, style: vText(13, 18, color: v.error)),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _checking ? null : _check,
                        icon: _checking
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Check for updates'),
                      ),
                      if (u.appAvailable)
                        FilledButton.icon(
                          onPressed: u.installing ? null : u.installApp,
                          icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                          label: Text(u.installing ? 'Installing…' : 'Install app update'),
                        ),
                      if (server != null && server.available && server.updatable)
                        FilledButton.icon(
                          onPressed: u.serverUpdating ? null : u.updateServer,
                          icon: const Icon(Icons.dns_outlined, size: 18),
                          label: Text(u.serverUpdating ? 'Updating server…' : 'Update server'),
                        ),
                      OutlinedButton.icon(
                        onPressed: () => showChangelog(context),
                        icon: const Icon(Icons.history_rounded, size: 18),
                        label: const Text('Changelog'),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }
}

/// CHANGELOG.md from GitHub's main branch, so it also shows what an available update brings.
class ChangelogDialog extends StatefulWidget {
  const ChangelogDialog({super.key});

  @override
  State<ChangelogDialog> createState() => _ChangelogDialogState();
}

class _ChangelogDialogState extends State<ChangelogDialog> {
  late final Future<String> _text = _load();

  static Future<String> _load() async {
    final r = await http.get(Uri.parse(_changelogUrl)).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw Exception('GitHub returned ${r.statusCode}');
    // Drop the file's own "# Changelog" title: the dialog has one.
    return r.body.replaceFirst(RegExp(r'^# .*\n+'), '');
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return AlertDialog(
      title: const Text("What's new"),
      content: SizedBox(
        width: 560,
        height: 520,
        child: FutureBuilder<String>(
          future: _text,
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                child: Text(
                  "Couldn't load the changelog (${snap.error}).",
                  textAlign: TextAlign.center,
                  style: vText(14, 20, color: v.textMuted),
                ),
              );
            }
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            return SingleChildScrollView(child: VMarkdown(data: snap.data!, fontSize: 14, lineHeight: 22));
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => launchUrl(Uri.parse(_releasesUrl), mode: LaunchMode.externalApplication),
          child: const Text('All releases'),
        ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
      ],
    );
  }
}
