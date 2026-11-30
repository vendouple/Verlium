import 'package:flutter/material.dart';

import '../api/api.dart';
import '../screens/connect_screen.dart';
import '../screens/home_screen.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'common.dart';
import 'whats_new.dart';

Future<void> showServerSettings(BuildContext context) =>
    showDialog(context: context, builder: (_) => const ServerSettingsDialog());

/// Server address, connection status, server updates and the changelog. App updates live in the ⚙ menu.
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
              'Connected · Verlium server ${h['version'] ?? ''}'
              '${commit != null && commit.length >= 7 ? ' · ${commit.substring(0, 7)}' : ''}',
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
    Updates.I.checkServer();
  }

  /// Server only. The app checks itself on startup and from Settings > Check for updates.
  Future<void> _check() async {
    setState(() {
      _checking = true;
      _checkResult = null;
    });
    await Updates.I.checkServer();
    final s = Updates.I.server;
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checkResult = s == null
          ? "Couldn't check the server."
          : s.available
          ? '${s.behind} new server change${s.behind == 1 ? '' : 's'} on GitHub'
                '${s.latestMessage != null ? ': "${s.latestMessage}"' : ''}.'
          : 'The server is up to date. It also checks on its own every few hours.';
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
                  heading('Server updates'),
                  Text(
                    'Server ${server?.version ?? ''}'.trim(),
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
                        label: const Text('Check for server updates'),
                      ),
                      if (server != null && server.available && server.updatable)
                        FilledButton.icon(
                          onPressed: u.serverUpdating ? null : () => showServerUpdate(context),
                          icon: const Icon(Icons.dns_outlined, size: 18),
                          label: Text(u.serverUpdating ? 'Updating server…' : 'Update server…'),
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
