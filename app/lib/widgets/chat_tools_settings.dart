import 'package:flutter/material.dart';

import '../api/api.dart';
import '../theme.dart';
import 'common.dart';
import 'notice_host.dart';

/// Settings → Chat tools (2.0.0): whether the chat may make or suggest Studio outputs (Auto / Off) and suggest
/// to-dos and reminders for the planner. Stored on the server, so every device gets the same.
Future<void> showChatToolsSettings(BuildContext context) {
  if (isPhone(context)) return showVSheet(context, title: 'Chat tools', builder: (_) => const ChatToolsSettings());
  return showDialog(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Chat tools'),
      content: const SizedBox(width: 480, child: ChatToolsSettings()),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Done'))],
    ),
  );
}

class ChatToolsSettings extends StatefulWidget {
  const ChatToolsSettings({super.key});

  @override
  State<ChatToolsSettings> createState() => _ChatToolsSettingsState();
}

class _ChatToolsSettingsState extends State<ChatToolsSettings> {
  String _studio = 'auto', _planner = 'on';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = Map<String, dynamic>.from(await Api.I.get('/settings/chat-tools'));
      _studio = r['studio'] == 'off' ? 'off' : 'auto';
      _planner = r['planner'] == 'off' ? 'off' : 'on';
    } catch (e) {
      _error = e.toString().contains('404')
          ? 'This server is older than 2.0.0 and has no chat tools. Update it from Server & updates.'
          : "Couldn't load the settings: $e";
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save(Map<String, String> change) async {
    final (studio, planner) = (_studio, _planner);
    setState(() {
      _studio = change['studio'] ?? _studio;
      _planner = change['planner'] ?? _planner;
    });
    try {
      await Api.I.put('/settings/chat-tools', change);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _studio = studio;
        _planner = planner;
      });
      toast(context, "Couldn't save: $e", level: 'error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    if (_loading) return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
    if (_error != null) {
      return Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 16), child: Text(_error!, style: vText(14, 20, color: v.textMuted)));
    }
    Widget section(IconData icon, Color tint, String title, String body, Widget control) => Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: v.tonal, borderRadius: BorderRadius.circular(24)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              ExpressiveBadge(icon: icon, color: tint, size: 40),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: vDisplay(16, 22, color: v.textTitle))),
            ]),
            const SizedBox(height: 8),
            Text(body, style: vText(13, 18, color: v.text)),
            const SizedBox(height: 12),
            control,
          ]),
        );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: isPhone(context) ? 16 : 0),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        section(
          Icons.auto_awesome_rounded,
          StudioType.quiz.tint(context),
          'Studio from the chat',
          'Auto: the chat suggests a quiz, flashcards, a report or PDF, an infographic, slides or a mind map when '
              'you ask for one or when it would help you revise. It shows a card, and nothing is made until you tap '
              'Create. Off: the chat never suggests Studio outputs.',
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'auto', icon: Icon(Icons.bolt_rounded), label: Text('Auto')),
                ButtonSegment(value: 'off', icon: Icon(Icons.block_rounded), label: Text('Off')),
              ],
              selected: {_studio},
              onSelectionChanged: (s) => _save({'studio': s.first}),
            ),
          ),
        ),
        section(
          Icons.checklist_rounded,
          v.amber,
          'To-do suggestions',
          'When you mention a deadline or work you have to do, the chat offers to add it to your planner and '
              'set a reminder. Nothing is added until you tap Add. It also knows what is due soon, so it can remind you.',
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Suggest to-dos and reminders', style: vText(14, 20, weight: FontWeight.w500, color: v.textStrong)),
            value: _planner == 'on',
            onChanged: (on) => _save({'planner': on ? 'on' : 'off'}),
          ),
        ),
      ]),
    );
  }
}
