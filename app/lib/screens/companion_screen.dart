import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/study.dart';
import '../state/planner_store.dart';
import '../api/api.dart';
import 'lexue_screen.dart';
import '../widgets/common.dart';
import '../widgets/planner_dialogs.dart';

const companionChannel = MethodChannel('verlium/companion');

class CompanionScreen extends StatefulWidget {
  final PlannerStore planner;
  const CompanionScreen(this.planner, {super.key});
  @override
  State<CompanionScreen> createState() => _CompanionState();
}

class _CompanionState extends State<CompanionScreen> {
  Json prefs = {'start': 0, 'end': 0, 'cap': 0};
  bool busy = true, tray = false, startup = false, shortcut = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final local = await SharedPreferences.getInstance();
      tray = local.getBool('tray') ?? false;
      shortcut = local.getBool('shortcut') ?? false;
      startup = local.getBool('startup') ?? false;
      final rows = await Study.fetch('settings');
      for (final row in rows) {
        if (row['id'] == 'companion') prefs.addAll(row['payload']);
      }
    } catch (e) {
      error = e.toString();
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      prefs['offset'] = DateTime.now().timeZoneOffset.inMinutes;
      await Study.put('settings', prefs, id: 'companion');
      if (Platform.isWindows) {
        await companionChannel.invokeMethod('tray', tray);
        await companionChannel.invokeMethod('startup', startup);
        final local = await SharedPreferences.getInstance();
        await local.setBool('tray', tray);
        await local.setBool('startup', startup);
      }
      if (Platform.isAndroid) {
        final accepted =
            await companionChannel.invokeMethod<bool>('captureShortcut', {'enabled': shortcut, 'ask': true}) ??
            false;
        if (!accepted) shortcut = false;
        final local = await SharedPreferences.getInstance();
        await local.setBool('shortcut', shortcut);
        if (!accepted) {
          throw Exception(
            'Enable notifications in Android settings for quick capture. Other preferences were saved.',
          );
        }
      }
      if (mounted) toast(context, 'Preferences saved');
    } catch (e) {
      error = e.toString();
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> school(String service) async {
    if (service == 'lexue') {
      await showFeedsDialog(context, widget.planner);
      return;
    }
    if (!Api.I.baseUrl.startsWith('https://') &&
        !['localhost', '127.0.0.1'].contains(Uri.parse(Api.I.baseUrl).host)) {
      toast(context, 'Use HTTPS for school connections.');
      return;
    }
    if (service == 'materials') {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => LexueScreen(widget.planner)));
      return;
    }
    final yanhe = service == 'yanhe';
    final user = TextEditingController(), token = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(yanhe ? 'Yanhe timetable · experimental' : 'DingTalk CalDAV'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                yanhe
                    ? 'Read the next seven days of classes using your authorized Yanhe session. Session expiry requires reconnecting.'
                    : 'Read your primary calendar with a dedicated CalDAV password.',
              ),
              const Text(
                'The server stores encrypted credentials and refreshes every six hours. Remove the calendar link to disconnect.',
              ),
              TextField(
                controller: user,
                obscureText: yanhe,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(labelText: yanhe ? 'Session cookie' : 'CalDAV account ID'),
              ),
              TextField(
                controller: token,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(labelText: yanhe ? 'Access token' : 'CalDAV password'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Connect')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    try {
      final r = await Api.I.post('/study/school', {
        'service': service,
        'account': user.text.trim(),
        'token': token.text.trim(),
      });
      await widget.planner.load();
      if (mounted) toast(context, "${r['events']} events synced");
    } catch (e) {
      if (mounted) toast(context, e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Companion & school')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error != null) Text(error!),
            if (Platform.isAndroid)
              SwitchListTile(
                title: const Text('Quick capture notification'),
                subtitle: const Text('Keep a shortcut in the notification shade to add tasks.'),
                value: shortcut,
                onChanged: busy ? null : (v) => setState(() => shortcut = v),
              ),
            if (Platform.isWindows) ...[
              SwitchListTile(
                value: tray,
                onChanged: (v) => setState(() => tray = v),
                title: const Text('Keep running in the tray'),
                subtitle: const Text('Ctrl + Alt + V opens quick capture.'),
              ),
              SwitchListTile(
                value: startup,
                onChanged: (v) => setState(() => startup = v),
                title: const Text('Start with Windows'),
              ),
            ],
            for (final (key, name, detail) in [
              ('brief', 'Morning briefing', 'Summarize upcoming work at 7 AM.'),
              (
                'nudges',
                'Deadline reminders',
                'Add missing reminders based on estimated work. Existing reminders stay in place.',
              ),
              (
                'watch',
                'Watch web sources',
                'Check selected web pages daily. Approve changes from Library before re-indexing.',
              ),
              (
                'reschedule',
                'Reschedule missed study sessions',
                'Move unfinished planned subtasks into free time before their parent deadline.',
              ),
            ])
              SwitchListTile(
                value: prefs[key] == true,
                title: Text(name),
                subtitle: Text(detail),
                onChanged: (v) => setState(() => prefs[key] = v),
              ),
            const Text('Quiet hours use this device’s current UTC offset. Matching hours disable quiet time.'),
            for (final (key, name) in [
              ('start', 'Quiet from'),
              ('end', 'Until'),
              ('cap', 'Daily limit · 0 for unlimited'),
            ])
              DropdownButtonFormField<int>(
                initialValue: prefs[key],
                key: ValueKey('$key${prefs[key]}'),
                decoration: InputDecoration(labelText: name),
                items: [
                  for (int i = 0; i < (key == 'cap' ? 101 : 24); i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(key == 'cap' ? '$i' : '${i.toString().padLeft(2, '0')}:00'),
                    ),
                ],
                onChanged: (v) => setState(() => prefs[key] = v),
              ),
            const SizedBox(height: 14),
            FilledButton(onPressed: busy ? null : save, child: const Text('Save preferences')),
            const Divider(height: 32),
            for (final (service, label) in [
              ('lexue', 'Lexue / Moodle calendar URL'),
              ('materials', 'Lexue assignments & course files'),
              ('yanhe', 'Yanhe Ketang classes'),
              ('dingtalk', 'DingTalk calendar'),
            ])
              ListTile(
                title: Text(label),
                trailing: const Icon(Icons.add_link),
                onTap: busy ? null : () => school(service),
              ),
            ListTile(
              title: const Text('Import timetable, screenshot or assignment'),
              trailing: const Icon(Icons.file_upload_outlined),
              onTap: () => showCaptureDialog(context, widget.planner),
            ),
          ],
        ),
      ),
    ),
  );
}
