import 'package:flutter/material.dart';

import '../state/compat.dart';
import '../state/updates.dart';
import '../theme.dart';
import 'common.dart';
import 'whats_new.dart';

/// Home-screen cards for an app/server mismatch, a new app build and a server update. Update cards can be
/// dismissed until the next check; the mismatch card (read-only or incompatible) stays until
/// it's fixed.
class UpdateBanners extends StatefulWidget {
  const UpdateBanners({super.key});

  @override
  State<UpdateBanners> createState() => _UpdateBannersState();
}

class _UpdateBannersState extends State<UpdateBanners> {
  bool _hideApp = false, _hideServer = false;

  @override
  void initState() {
    super.initState();
    Compat.I.check();
    // 2.0.0: a new version opens its "what's new" popup (desktop) or drawer (phone) once on its own.
    Updates.I.check().then((_) {
      if (mounted) promptUpdatesOnce(context);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Updates.I, Compat.I]),
        builder: (context, _) {
          final u = Updates.I;
          final server = u.server;
          final c = Compat.I.result;
          return Column(children: [
            if (c.level != CompatLevel.ok)
              _Card(
                icon: Icons.sync_problem_rounded,
                title: c.title ?? 'App and server versions differ',
                body: [
                  c.message ?? '',
                  if (c.updateApp && u.installing) 'Downloading and installing…',
                  if (!c.updateApp && u.serverUpdating) 'Updating; the server restarts and is back in about a minute…',
                  if (!c.updateApp && server != null && !server.updatable)
                    server.note ?? 'Update it on the VPS with infra/deploy.sh.',
                ].where((s) => s.isNotEmpty).join(' '),
                busy: c.updateApp ? u.installing : u.serverUpdating,
                action: c.updateApp
                    ? (u.appAvailable ? 'Update app' : null)
                    : (server != null && server.updatable ? 'Update server' : null),
                onAction: c.updateApp
                    ? u.installApp
                    : () async {
                        await u.updateServer();
                        await Compat.I.check();
                      },
                onDismiss: null,
              ),
            if (u.appAvailable && !_hideApp)
              _Card(
                icon: Icons.system_update_alt_rounded,
                title: 'Verlium ${u.app!.label} is available',
                body: 'You have $appVersion.${u.installing ? ' Downloading and installing…' : ' See what changes.'}',
                busy: u.installing,
                action: "What's new",
                onAction: () => showAppUpdate(context),
                onDismiss: () => setState(() => _hideApp = true),
              ),
            if (server != null && server.available && !_hideServer)
              _Card(
                icon: Icons.dns_outlined,
                title: 'Server update available',
                body: [
                  '${server.behind} new change${server.behind == 1 ? '' : 's'} on GitHub'
                      '${server.latestMessage != null ? ': "${server.latestMessage}"' : ''}.',
                  if (!server.updatable) server.note ?? 'Update it on the VPS with infra/deploy.sh.',
                  if (u.serverUpdating) 'Updating; the server restarts and is back in about a minute…',
                ].join(' '),
                busy: u.serverUpdating,
                action: server.updatable ? 'Update server…' : "What's new",
                onAction: () => showServerUpdate(context),
                onDismiss: () => setState(() => _hideServer = true),
              ),
            if (u.error != null && !u.installing && !u.serverUpdating)
              ErrorBox(message: u.error!),
          ]);
        },
      );
}

class _Card extends StatelessWidget {
  final IconData icon;
  final String title, body;
  final String? action;
  final bool busy;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;
  const _Card(
      {required this.icon,
      required this.title,
      required this.body,
      required this.action,
      required this.busy,
      required this.onAction,
      required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(color: v.sourceGuide, borderRadius: BorderRadius.circular(28)),
      child: Row(children: [
        ExpressiveBadge(icon: icon, color: v.link, size: 44),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: vDisplay(16, 22, color: v.textTitle)),
            const SizedBox(height: 2),
            Text(body, style: vText(13, 18, color: v.text)),
          ]),
        ),
        const SizedBox(width: 8),
        if (busy)
          const Padding(
            padding: EdgeInsets.all(12),
            child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else ...[
          if (action != null) FilledButton(onPressed: onAction, child: Text(action!)),
          if (onDismiss != null)
            IconButton(tooltip: 'Not now', icon: const Icon(Icons.close, size: 18), onPressed: onDismiss),
        ],
      ]),
    );
  }
}
