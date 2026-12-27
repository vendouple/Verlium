import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../state/planner_store.dart';
import '../theme.dart';
import '../widgets/activity_panel.dart';
import '../widgets/common.dart';
import '../widgets/logo.dart';
import '../widgets/notebook_icon.dart';
import '../widgets/planner_widgets.dart';
import '../widgets/settings_menu.dart';
import '../widgets/update_banner.dart';
import 'notebook_screen.dart';
import 'planner_screen.dart';
import 'study_screen.dart';
import 'companion_screen.dart';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/planner_dialogs.dart';
import 'package:flutter/services.dart';

final dateFmt = DateFormat('MMM d, y');

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Notebook>? _notebooks;
  String? _error;
  bool _grid = true;
  String _query = '';
  final _planner = PlannerStore();

  @override
  void initState() {
    super.initState();
    _load();
    _planner.addListener(_plannerChanged);
    _planner.load();
    _native();
  }

  final _shown=<String>{};
  void _plannerChanged(){
    if(!mounted||_planner.loading)return;
    if(Platform.isAndroid){
      final count=_planner.items.where((i)=>i.isDeadline&&!i.done).length;
      companionChannel.invokeMethod('widget','$count open tasks').catchError((_){});
    }
    if(Platform.isWindows){
      for(final item in _planner.reminders){
        if(_shown.add('${item.id}:${item.remindAt}')){
          companionChannel.invokeMethod('notify',item.title).catchError((_){});
        }
      }
    }
  }

  Future<void> _native()async{
    companionChannel.setMethodCallHandler((call)async{
      if(!mounted||call.method!='capture')return;
      final data=call.arguments as Map?;
      if(data?['error']!=null){toast(context,data!['error']);return;}
      await showCaptureDialog(context,_planner,initial:data?['text']??'',filename:data?['filename'],bytes:data?['bytes']);
    });
    try{
      if(Platform.isWindows){
        final prefs=await SharedPreferences.getInstance();
        if(mounted)await companionChannel.invokeMethod('tray',prefs.getBool('tray')??false);
      }else if(Platform.isAndroid){
        await companionChannel.invokeMethod('ready');
        final prefs=await SharedPreferences.getInstance();
        if(prefs.getBool('shortcut')==true){
          await companionChannel.invokeMethod('captureShortcut',{'enabled':true,'ask':false});
        }
      }
    }on MissingPluginException catch(_){}
  }

  @override
  void dispose() {
    companionChannel.setMethodCallHandler(null);
    _planner.removeListener(_plannerChanged);
    _planner.dispose();
    super.dispose();
  }

  Future<void> _commands()async{
    final options=<String,VoidCallback>{
      'Planner · Ctrl+P':_openPlanner,'New notebook':_create,
      'Quick capture':()=>showCaptureDialog(context,_planner),
      for(final (i,name) in ['Study assistant','Review','Practice & exams','Library'].indexed)
        name:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>StudyScreen(_planner,i))),
      for(final n in _notebooks??<Notebook>[])'Open ${n.title}':()=>_open(n),
    };
    var search='';
    final command=await showDialog<String>(context:context,builder:(c)=>StatefulBuilder(builder:(c,update)=>AlertDialog(
      title:TextField(autofocus:true,onChanged:(v)=>update(()=>search=v.toLowerCase()),decoration:const InputDecoration(hintText:'Find a command or notebook')),
      content:SizedBox(width:540,child:ListView(shrinkWrap:true,children:[for(final key in options.keys)
        if(key.toLowerCase().contains(search))ListTile(title:Text(key),onTap:()=>Navigator.pop(c,key))])))));
    if(mounted)options[command]?.call();
  }

  Future<void> _openPlanner() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlannerScreen(store: _planner)));
    _planner.load();
  }

  Future<void> _load() async {
    try {
      final list = await Api.I.get('/notebooks') as List;
      if(!mounted)return;
      setState(() {
        _notebooks = [for (final n in list) Notebook.fromJson(n)];
        _error = null;
      });
    } catch (e) {
      if(mounted)setState(() => _error = e.toString());
    }
  }

  Future<void> _create() async {
    final nb = Notebook.fromJson(await Api.I.post('/notebooks', {}));
    if (!mounted) return;
    await _open(nb, addSources: true);
  }

  Future<void> _open(Notebook nb, {bool addSources = false}) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => NotebookScreen(notebookId: nb.id, openAddSources: addSources)));
    if(!mounted)return;
    _planner.load();
    _load();
  }

  Future<void> _rename(Notebook nb) async {
    final t = await promptText(context, title: 'Edit title', initial: nb.title, label: 'Title');
    if (t == null || t.trim().isEmpty) return;
    await Api.I.patch('/notebooks/${nb.id}', {'title': t.trim()});
    _load();
  }

  Future<void> _icon(Notebook nb) async {
    if (await pickNotebookIcon(context, nb) != null) _load();
  }

  Future<void> _coursePlanner(Notebook nb) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => PlannerScreen(store: _planner, initialCourse: nb.id)));
    _planner.load();
  }

  Future<void> _delete(Notebook nb) async {
    final ok = await confirm(context,
        title: 'Delete notebook?', body: 'Move "${nb.title}" to Trash? You can restore it in Library on server 3.0 or newer.', action: 'Delete');
    if (!ok) return;
    await Api.I.delete('/notebooks/${nb.id}');
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    final w = MediaQuery.sizeOf(context).width;
    final grid = _grid && w >= 600;
    final items = (_notebooks ?? [])
        .where((n) => _query.isEmpty || n.title.toLowerCase().contains(_query.toLowerCase()))
        .toList();

    return CallbackShortcuts(bindings:{
      const SingleActivator(LogicalKeyboardKey.keyK,control:true):_commands,
      const SingleActivator(LogicalKeyboardKey.keyP,control:true):_openPlanner,
    },child:Focus(autofocus:true,child:Scaffold(
      body: SafeArea(
        child: Column(children: [
          SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                const VerliumLogo(size: 32, showText: true),
                const Spacer(),
                if (w >= 700)
                  SizedBox(
                    width: 256,
                    height: 36,
                    child: TextField(
                      onChanged: (q) => setState(() => _query = q),
                      style: vText(14, 20),
                      decoration: InputDecoration(
                        hintText: 'Search notebooks',
                        prefixIcon: const Icon(Icons.search, size: 20),
                        contentPadding: EdgeInsets.zero,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: v.outline)),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999), borderSide: BorderSide(color: v.outline)),
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                if (w >= 600)
                  OutlinedButton.icon(
                    onPressed: _openPlanner,
                    icon: const Icon(Icons.event_note_outlined, size: 18),
                    label: const Text('Planner'),
                  )
                else
                  IconButton(tooltip: 'Planner', icon: const Icon(Icons.event_note_outlined), onPressed: _openPlanner),
                const SizedBox(width: 8),
                if (w >= 600)
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: true, icon: Icon(Icons.grid_view_rounded, size: 18)),
                      ButtonSegment(value: false, icon: Icon(Icons.view_list_rounded, size: 18)),
                    ],
                    selected: {_grid},
                    onSelectionChanged: (s) => setState(() => _grid = s.first),
                  ),
                if (w < 700) const ActivityButton(),
                if(w>=950)IconButton(onPressed:_commands,tooltip:'Commands (Ctrl+K)',icon:const Icon(Icons.keyboard_command_key)),
                const SettingsButton(),
              ]),
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => Future.wait([_load(), _planner.load()]),
              child: ListView(
                padding: EdgeInsets.symmetric(horizontal: w >= 600 ? 48 : 16, vertical: 16),
                children: [
                  const UpdateBanners(),
                  StudyStrip(_planner),
                  RemindersCard(store: _planner),
                  ListenableBuilder(
                    listenable: _planner,
                    builder: (context, _) => _planner.error != null && _planner.items.isEmpty
                        ? const SizedBox.shrink()
                        : DueSoonStrip(store: _planner, onOpen: _openPlanner),
                  ),
                  Row(children: [
                    Expanded(
                      child: Text('Recent notebooks',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: w < 600 ? vDisplay(24, 30, color: v.textTitle) : vDisplay(32, 40, color: v.textTitle)),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: v.primaryTonal,
                          foregroundColor: v.onPrimaryTonal,
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 20)),
                      onPressed: _create,
                      icon: const Icon(Icons.add, size: 20),
                      label: Text(w < 600 ? 'New' : 'New notebook'),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  if (_error != null) ErrorBox(message: _error!, onRetry: _load),
                  if (_notebooks == null && _error == null)
                    const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
                  if (_notebooks != null && _notebooks!.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(48),
                      child: Center(
                          child: Text('Create your first notebook to get started.',
                              style: vText(15, 20, color: v.textMuted))),
                    ),
                  if (grid)
                    LayoutBuilder(builder: (context, c) {
                      final cols = (c.maxWidth / 300).floor().clamp(1, 6);
                      final cardW = (c.maxWidth - 8 * (cols - 1)) / cols;
                      return Wrap(spacing: 8, runSpacing: 8, children: [
                        _NewCard(width: cardW, onTap: _create),
                        for (final nb in items)
                          SizedBox(
                            width: cardW,
                            child: _NotebookCard(
                                nb: nb,
                                onOpen: () => _open(nb),
                                onRename: () => _rename(nb),
                                onIcon: () => _icon(nb),
                                onPlanner: () => _coursePlanner(nb),
                                onDelete: () => _delete(nb)),
                          ),
                      ]);
                    })
                  else
                    for (final nb in items)
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        leading: NotebookIcon(nb, size: 24),
                        title: Text(nb.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: vText(15, 20)),
                        subtitle: Text(_meta(nb), style: vText(12, 16, color: v.textMuted)),
                        trailing: _NotebookMenu(
                            onRename: () => _rename(nb),
                            onIcon: () => _icon(nb),
                            onPlanner: () => _coursePlanner(nb),
                            onDelete: () => _delete(nb)),
                        onTap: () => _open(nb),
                      ),
                ],
              ),
            ),
          ),
        ]),
      ),
    )));
  }
}

String _meta(Notebook nb) =>
    '${nb.createdAt != null ? dateFmt.format(nb.createdAt!) : ''} · ${nb.sourceCount} source${nb.sourceCount == 1 ? '' : 's'}';

class _NewCard extends StatelessWidget {
  final double width;
  final VoidCallback onTap;
  const _NewCard({required this.width, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return PressSquish(child: SizedBox(
      width: width,
      height: 185,
      child: Material(
        color: v.tonal,
        borderRadius: BorderRadius.circular(40),
        child: InkWell(
          borderRadius: BorderRadius.circular(40),
          onTap: onTap,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              width: 68,
              height: 68,
              decoration: ShapeDecoration(color: v.primaryTonal, shape: const CookieBorder()),
              child: Icon(Icons.add_rounded, size: 34, color: v.onPrimaryTonal),
            ),
            const SizedBox(height: 16),
            Text('Create new notebook', style: vDisplay(17, 24, weight: FontWeight.w600, color: v.textStrong)),
          ]),
        ),
      ),
    ));
  }
}

class _NotebookCard extends StatelessWidget {
  final Notebook nb;
  final VoidCallback onOpen, onRename, onIcon, onPlanner, onDelete;
  const _NotebookCard(
      {required this.nb,
      required this.onOpen,
      required this.onRename,
      required this.onIcon,
      required this.onPlanner,
      required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final v = context.v;
    return PressSquish(child: SizedBox(
      height: 185,
      child: Material(
        color: v.tonal,
        borderRadius: BorderRadius.circular(40),
        child: InkWell(
          borderRadius: BorderRadius.circular(40),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 24, 16, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: NotebookIcon(nb, size: 36),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Planner',
                  onPressed: onPlanner,
                  icon: Icon(Icons.checklist_rounded, color: v.iconMuted),
                ),
                _NotebookMenu(onRename: onRename, onIcon: onIcon, onPlanner: onPlanner, onDelete: onDelete),
              ]),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(nb.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: vDisplay(20, 24, weight: FontWeight.w600, color: v.textTitle)),
              ),
              const SizedBox(height: 8),
              Text(_meta(nb), style: vText(15, 20, color: v.textMuted)),
            ]),
          ),
        ),
      ),
    ));
  }
}

class _NotebookMenu extends StatelessWidget {
  final VoidCallback onRename, onIcon, onPlanner, onDelete;
  const _NotebookMenu({required this.onRename, required this.onIcon, required this.onPlanner, required this.onDelete});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        icon: Icon(Icons.more_vert, color: context.v.iconMuted),
        onSelected: (v) => switch (v) {
          'rename' => onRename(),
          'icon' => onIcon(),
          'planner' => onPlanner(),
          _ => onDelete(),
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'rename', child: MenuRow(Icons.edit_outlined, 'Edit title')),
          PopupMenuItem(value: 'icon', child: MenuRow(Icons.emoji_emotions_outlined, 'Change icon')),
          PopupMenuItem(value: 'planner', child: MenuRow(Icons.checklist_rounded, 'Planner and to-dos')),
          PopupMenuItem(value: 'delete', child: MenuRow(Icons.delete_outline, 'Delete')),
        ],
      );
}
