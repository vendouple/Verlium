import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/models.dart';
import '../state/notebook_store.dart';
import '../theme.dart';
import 'common.dart';
import 'planner_dialogs.dart';
import '../state/planner_store.dart';

/// Cards under an answer for what the chat suggested with its tools (2.0.0): a Studio output to make, and to-dos
/// or reminders to add to the planner. Nothing happens until the user taps Create or Add.
class ChatActionCards extends StatelessWidget {
  final NotebookStore store;
  final ChatMessage message;
  const ChatActionCards({super.key, required this.store, required this.message});

  @override
  Widget build(BuildContext context) {
    final shown = message.actions.where((a) => a.status != 'dismissed').toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final a in shown)
          TweenAnimationBuilder<double>(
            key: ValueKey(a.id),
            tween: Tween(begin: 0, end: 1),
            duration: VMotion.slow,
            curve: VMotion.spatial,
            builder: (context, t, child) => Opacity(
              opacity: t.clamp(0, 1),
              child: Transform.translate(offset: Offset(0, (1 - t) * 16), child: child),
            ),
            child: a.kind=='save'?_SaveCard(store,message,a):a.kind == 'studio'
                ? _StudioCard(store: store, message: message, action: a)
                : _TasksCard(store: store, message: message, action: a),
          ),
      ]),
    );
  }
}

StudioType? _studioType(String t) => StudioType.values.where((s) => s.name == t).firstOrNull;

class _Shell extends StatelessWidget {
  final Color tint;
  final IconData icon;
  final String eyebrow, title;
  final String? subtitle;
  final Widget? body;
  final List<Widget> actions;
  const _Shell({
    required this.tint,
    required this.icon,
    required this.eyebrow,
    required this.title,
    this.subtitle,
    this.body,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(tint.withValues(alpha: .10), v.card),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: tint.withValues(alpha: .28)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ExpressiveBadge(icon: icon, color: tint, size: 44),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(eyebrow.toUpperCase(),
                  style: vText(11, 16, weight: FontWeight.w700, color: tint).copyWith(letterSpacing: .8)),
              const SizedBox(height: 2),
              Text(title, style: vDisplay(17, 22, color: v.textTitle)),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(subtitle!, style: vText(13, 18, color: v.text)),
              ],
            ]),
          ),
        ]),
        if (body != null) ...[const SizedBox(height: 10), body!],
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: actions),
          ),
        ],
      ]),
    );
  }
}

class _StudioCard extends StatefulWidget {
  final NotebookStore store;
  final ChatMessage message;
  final ChatAction action;
  const _StudioCard({required this.store, required this.message, required this.action});

  @override
  State<_StudioCard> createState() => _StudioCardState();
}

class _StudioCardState extends State<_StudioCard> {
  bool _busy = false;

  Future<void> _create() async {
    setState(() => _busy = true);
    try {
      await widget.store.acceptAction(widget.message, widget.action);
    } catch (e) {
      if (mounted) toast(context, "Couldn't start it: $e", level: 'error');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final type = _studioType(a.type);
    final tint = type?.tint(context) ?? context.v.primary;
    final label = type?.label ?? a.type;
    final output = a.outputId == null ? null : widget.store.outputs.where((o) => o.id == a.outputId).firstOrNull;
    if (a.error != null) {
      return _Shell(
        tint: context.v.error,
        icon: Icons.error_outline_rounded,
        eyebrow: label,
        title: a.title,
        subtitle: "${a.error}. You can make it from the Studio panel.",
      );
    }
    if (a.status == 'accepted') {
      final ready = output != null && !output.busy;
      return _Shell(
        tint: tint,
        icon: type?.icon ?? Icons.auto_awesome_rounded,
        eyebrow: ready ? '$label ready' : '$label · making it in Studio',
        title: a.title,
        subtitle: ready ? null : 'It appears in Studio when it\'s done; you can keep chatting.',
        body: ready ? null : const LinearProgressIndicator(),
        actions: [
          if (output != null)
            FilledButton.tonalIcon(
              onPressed: () => widget.store.showOutput(output),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Open'),
            ),
        ],
      );
    }
    return _Shell(
      tint: tint,
      icon: type?.icon ?? Icons.auto_awesome_rounded,
      eyebrow: a.requested ? 'Ready to make · $label' : 'Suggested · $label',
      title: a.title,
      subtitle: [a.reason, if (a.focus.isNotEmpty && a.focus != a.reason) a.focus].where((s) => s.isNotEmpty).join('\n'),
      actions: [
        TextButton(onPressed: _busy ? null : () => widget.store.dismissAction(widget.message, a), child: const Text('Not now')),
        FilledButton.icon(
          onPressed: _busy ? null : _create,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.auto_awesome_rounded, size: 18),
          label: Text('Create $label'),
        ),
      ],
    );
  }
}

class _TasksCard extends StatefulWidget {
  final NotebookStore store;
  final ChatMessage message;
  final ChatAction action;
  const _TasksCard({required this.store, required this.message, required this.action});

  @override
  State<_TasksCard> createState() => _TasksCardState();
}

class _TasksCardState extends State<_TasksCard> {
  late final _chosen = List<bool>.filled(widget.action.items.length, true);
  bool _busy = false;

  Future<void> _add() async {
    setState(() => _busy = true);
    try {
      await widget.store.acceptAction(widget.message, widget.action,
          items: [for (var i = 0; i < _chosen.length; i++) if (_chosen[i]) widget.action.items[i]]);
    } catch (e) {
      if (mounted) toast(context, "Couldn't add them: $e", level: 'error');
    }
    if (mounted) setState(() => _busy = false);
  }

  static String? _when(Map<String, dynamic> j, String key) {
    final d = plannerDate(j[key]);
    if (d == null) return null;
    final allDay = j[key].toString().length == 10;
    return allDay ? DateFormat('EEE d MMM').format(d) : DateFormat('EEE d MMM, HH:mm').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final a = widget.action;
    final tint = v.amber;
    final n = _chosen.where((c) => c).length;
    if (a.status == 'accepted') {
      final added = a.itemIds.length;
      return _Shell(
        tint: v.green,
        icon: Icons.task_alt_rounded,
        eyebrow: 'Planner',
        title: 'Added $added item${added == 1 ? '' : 's'} to your planner',
        subtitle: a.items.any((i) => i['remind_at'] != null) ? 'You\'ll be reminded at the times shown.' : null,
      );
    }
    return _Shell(
      tint: tint,
      icon: Icons.checklist_rounded,
      eyebrow: 'Suggested · To-do',
      title: a.items.length == 1 ? 'Add this to your planner?' : 'Add these to your planner?',
      subtitle: a.reason,
      body: Column(children: [
        for (var i = 0; i < a.items.length; i++)
          Material(
            type: MaterialType.transparency,
            child: CheckboxListTile(
              secondary: IconButton(icon: const Icon(Icons.edit_outlined),tooltip:'Edit proposal',onPressed:_busy?null:()async{
                final planner=PlannerStore();
                try{
                  await planner.load();
                  if(!context.mounted)return;
                  final edited=await editPlannerItem(context,planner,PlannerItem.fromJson(a.items[i]),save:false);
                  if(edited!=null&&mounted)setState(()=>a.items[i]=edited.toJson());
                }finally{planner.dispose();}
              }),
              value: _chosen[i],
              onChanged: _busy ? null : (x) => setState(() => _chosen[i] = x ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              dense: true,
              title: Text(a.items[i]['title']?.toString() ?? '', style: vText(14, 20, weight: FontWeight.w600, color: v.textStrong)),
              subtitle: Wrap(spacing: 6, runSpacing: 4, children: [
                if (_when(a.items[i], 'due_at') case final due?) _Chip(icon: Icons.event_rounded, label: due),
                if (_when(a.items[i], 'remind_at') case final r?) _Chip(icon: Icons.notifications_active_outlined, label: 'Remind $r'),
                if (a.items[i]['kind'] != null && a.items[i]['kind'] != 'task')
                  _Chip(icon: Icons.label_outline_rounded, label: a.items[i]['kind'].toString()),
              ]),
            ),
          ),
      ]),
      actions: [
        TextButton(onPressed: _busy ? null : () => widget.store.dismissAction(widget.message, a), child: const Text('Not now')),
        FilledButton.icon(
          onPressed: _busy || n == 0 ? null : _add,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.add_task_rounded, size: 18),
          label: Text(n == a.items.length && n > 1 ? 'Add all $n' : 'Add $n'),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  final IconData icon;
  final String label;
  const _Chip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: v.greyFill, borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: v.textMuted),
        const SizedBox(width: 4),
        Text(label, style: vText(12, 16, color: v.text)),
      ]),
    );
  }
}

class _SaveCard extends StatefulWidget{
  final NotebookStore store;
  final ChatMessage message;
  final ChatAction action;
  const _SaveCard(this.store,this.message,this.action);
  @override
  State<_SaveCard> createState()=>_SaveCardState();
}

class _SaveCardState extends State<_SaveCard>{
  bool busy=false;
  @override
  Widget build(BuildContext context){
    final a=widget.action;
    return Card(child:ListTile(title:Text(a.title),
      subtitle:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(a.focus,maxLines:3,overflow:TextOverflow.ellipsis),
        if(a.status=='accepted')const Text('Saved')else Wrap(children:[
          TextButton(onPressed:busy?null:()=>widget.store.dismissAction(widget.message,a),child:const Text('Dismiss')),
          FilledButton.tonal(onPressed:busy?null:()async{
            final text=await promptText(context,title:a.title,initial:a.focus,label:a.type=='note'?'Note':'New source',maxLines:a.type=='link'?2:8);
            if(text==null||text.trim().isEmpty||!mounted)return;
            setState(()=>busy=true);
            try{await widget.store.acceptSave(widget.message,a,text.trim());}
            catch(e){if(context.mounted)toast(context,e.toString());}
            finally{if(mounted)setState(()=>busy=false);}
          },child:Text(a.type=='note'?'Review note':'Review source')),
        ]),
      ])));
  }
}
