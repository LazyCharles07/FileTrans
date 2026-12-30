import 'dart:async';
import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:path/path.dart' as p;
import 'generated/frb_generated.dart';
import 'locations.dart';
import 'model.dart';

part 'browser.dart';
part 'devices.dart';
part 'tasks.dart';
part 'storage.dart';
part 'receive.dart';

const blue = Color(0xff3563e9);
const green = Color(0xff15966a);
const muted = Color(0xff78869e);
const radius = BorderRadius.all(Radius.circular(15));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final bin = p.dirname(Platform.resolvedExecutable);
    final library = switch (Platform.operatingSystem) {
      'windows' => p.join(bin, 'filetrans_core.dll'),
      'linux' => p.join(bin, 'lib', 'libfiletrans_core.so'),
      _ => 'libfiletrans_core.so',
    };
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
    runApp(const ProviderScope(child: FileTrans()));
  } catch (e) {
    runApp(MaterialApp(
        home: Scaffold(body: Center(child: SelectableText('无法加载传输引擎\n$e')))));
  }
}

class FileTrans extends StatelessWidget {
  const FileTrans({super.key});
  ThemeData theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final colors =
        ColorScheme.fromSeed(seedColor: blue, brightness: brightness).copyWith(
      primary: dark ? const Color(0xff98b5ff) : blue,
      surface: dark ? const Color(0xff1c2331) : Colors.white,
      onSurface: dark ? const Color(0xffecf0fb) : const Color(0xff192338),
      onSurfaceVariant:
          dark ? const Color(0xffafbdd1) : const Color(0xff56657d),
      outlineVariant: dark ? const Color(0xff333d50) : const Color(0xffe5eaf3),
    );
    return ThemeData(
      useMaterial3: true,
      fontFamilyFallback: switch (Platform.operatingSystem) {
        'windows' => const ['Microsoft YaHei UI', 'Microsoft YaHei'],
        'linux' => const ['Noto Sans CJK SC'],
        _ => null,
      },
      colorScheme: colors,
      scaffoldBackgroundColor:
          dark ? const Color(0xff111723) : const Color(0xfff4f7fc),
      dividerColor: colors.outlineVariant,
      dividerTheme: DividerThemeData(
          color: colors.outlineVariant, thickness: 1, space: 1),
      tooltipTheme:
          const TooltipThemeData(waitDuration: Duration(milliseconds: 450)),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        side: BorderSide(
            color: colors.onSurfaceVariant.withValues(alpha: .62), width: 1.4),
      ),
      navigationBarTheme: NavigationBarThemeData(
          backgroundColor: colors.surface,
          indicatorColor: colors.primary.withValues(alpha: .12),
          height: 68,
          labelTextStyle:
              const WidgetStatePropertyAll(TextStyle(fontSize: 12))),
      iconTheme: IconThemeData(color: colors.onSurfaceVariant, size: 21),
      inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(borderRadius: radius)),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 12))),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'FileTrans',
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: const Desk());
}

class Desk extends ConsumerStatefulWidget {
  const Desk({super.key});
  @override
  ConsumerState<Desk> createState() => _Desk();
}

class _Desk extends ConsumerState<Desk> {
  late final Transfers m;
  int page = 0;
  Directory? currentFolder;
  bool ready = false, busy = false, showing = false;
  String? initError;
  String? lastFinished;
  bool seenHistory = false;
  final prompts = <String>{};
  Set<String> selected = const {};
  final browser = GlobalKey<_Browser>();
  final pages = const ['我的文件', '传输队列', '历史记录', '设置'];
  final icons = const [
    Icons.folder_outlined,
    Icons.swap_vert_rounded,
    Icons.history_rounded,
    Icons.tune_rounded
  ];

  @override
  void initState() {
    super.initState();
    m = ref.read(model);
    m.addListener(incoming);
    platform.setMethodCallHandler((call) async {
      if (call.method == 'shared') {
        choose((call.arguments as List).cast<String>());
        if (selected.any((p) => p.startsWith('ftsrc:t/')))
          toast('已加入待发送清单，临时分享授权失效后需重新选择');
        browser.currentState?.reload();
        setState(() => page = 0);
      }
      if (call.method == 'failure') toast(call.arguments.toString());
    });
    init();
  }

  Future<void> init() async {
    try {
      await m.init();
      if (mounted) setState(() => ready = true);
    } catch (e) {
      if (mounted) setState(() => initError = e.toString());
    }
  }

  @override
  void dispose() {
    platform.setMethodCallHandler(null);
    m.removeListener(incoming);
    super.dispose();
  }

  void toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> run(Future<void> Function() operation) async {
    try {
      await operation();
      await m.refresh();
    } catch (e) {
      toast(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> toggle() async {
    if (busy) return;
    setState(() => busy = true);
    await run(() async {
      if (m.online) {
        await request('close');
        if (Platform.isAndroid) await platform.invokeMethod('release');
        return;
      }
      if (Platform.isAndroid) await platform.invokeMethod('permission');
      try {
        final lans = (await request('interfaces') as List)
            .map((l) => l['ip'] as String)
            .toSet()
            .toList();
        if (lans.isEmpty) throw Exception('未找到局域网，请连接 Wi-Fi 或以太网');
        final ip = lans.length == 1 ? lans.first : await pick('选择局域网接口', lans);
        if (ip == null) {
          if (Platform.isAndroid) await platform.invokeMethod('release');
          return;
        }
        await request('open', {'name': m.name, 'ip': ip});
      } catch (_) {
        if (Platform.isAndroid) await platform.invokeMethod('release');
        rethrow;
      }
    });
    if (mounted) setState(() => busy = false);
  }

  Future<String?> pick(String title, List<String> options) =>
      showDialog<String>(
          context: context,
          builder: (ctx) => SimpleDialog(title: Text(title), children: [
                for (final value in options)
                  SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, value),
                      child: Text(value))
              ]));

  Future<String?> ask(String title, String hint,
      {bool secret = false,
      String initial = '',
      bool receiving = false}) async {
    String value = initial;
    bool hidden = secret;
    return showDialog<String>(
        context: context,
        barrierDismissible: !secret,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
              final valid = secret
                  ? RegExp(r'^[0-9A-Za-z]{6,64}$').hasMatch(value)
                  : value.trim().isNotEmpty;
              void submit() {
                if (valid) Navigator.pop(ctx, value.trim());
              }

              return AlertDialog(
                  title: Text(title),
                  content: SizedBox(
                      width: 340,
                      child: TextFormField(
                          autofocus: true,
                          initialValue: initial,
                          obscureText: hidden,
                          autocorrect: false,
                          enableSuggestions: false,
                          maxLength: secret ? 64 : 96,
                          decoration: InputDecoration(
                              labelText: hint,
                              suffixIcon: secret
                                  ? IconButton(
                                      onPressed: () =>
                                          update(() => hidden = !hidden),
                                      icon: Icon(hidden
                                          ? Icons.visibility_outlined
                                          : Icons.visibility_off_outlined))
                                  : null),
                          onFieldSubmitted: (_) => submit(),
                          onChanged: (s) => update(() => value = s))),
                  actions: [
                    TextButton(
                        onPressed: () =>
                            Navigator.pop(ctx, receiving ? '' : null),
                        child: Text(receiving ? '拒绝' : '取消')),
                    FilledButton(
                        onPressed: valid ? submit : null,
                        child: Text(secret ? '确认口令' : '确定'))
                  ]);
            }));
  }

  void choose(Iterable<String> paths) {
    // Each drag keeps a snapshot, shared by all selected rows until it changes.
    setState(() => selected = paths.toSet());
  }

  Future<void> sendTo(
      {String? address, List<String>? files, bool cache = false}) async {
    if (!m.online) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: const Text('请先开启传输通道'),
            action: SnackBarAction(label: '开启通道', onPressed: toggle)));
      return;
    }
    var paths = files ?? selected.toList();
    if (m.androidStorage && files != null) {
      for (final path in files) {
        if (p.basename(p.dirname(path)).startsWith('.send-') &&
            !await FileSystemEntity.isDirectory(p.dirname(path))) {
          final type = await pick('临时副本已清理，请重新选择原文件', ['选择文件', '选择文件夹']);
          if (type == null) return;
          paths = await importFiles(type == '选择文件夹');
          if (paths.isEmpty) return;
          break;
        }
      }
    }
    if (paths.isEmpty) {
      final picked = await importFiles(false);
      if (picked.isEmpty) return;
      paths.addAll(picked);
    }
    if (address == null) {
      const manual = '手动连接';
      final choices = {
        for (final d in m.peers)
          "${d['name']}  ·  ${d['addr']}": d['addr'] as String
      };
      final target = choices.isEmpty
          ? manual
          : await pick('发送到', [...choices.keys, manual]);
      if (target == null) return;
      address = target == manual
          ? await ask('手动连接', '例如 192.168.1.12:45800')
          : choices[target];
    }
    if (address == null) return;
    final pass = await ask('发送 ${paths.length} 项到\n$address', '设置 6–64 位数字或字母',
        secret: true);
    if (pass == null) return;
    if (cache) {
      final answer =
          await pick('兼容发送会在应用内临时复制所选系统文件。成功后自动清理，中断时保留以便续传。', ['取消', '复制并发送']);
      if (answer != '复制并发送') return;
      toast('正在准备临时副本，请保持应用打开');
      paths =
          (await platform.invokeListMethod<String>('cache', {'paths': paths}))!;
    }
    await request('send', {'addr': address, 'paths': paths, 'code': pass});
    choose([]);
    setState(() => page = 1);
    await enableBackground();
  }

  Future<List<String>> importFiles(bool folder) async {
    if (m.androidStorage) {
      final result =
          await platform.invokeListMethod<String>(folder ? 'folder' : 'files');
      browser.currentState?.reload();
      return result ?? [];
    }
    if (folder) {
      final dir = await FilePicker.platform.getDirectoryPath();
      return dir == null ? [] : [dir];
    }
    final result = await FilePicker.platform.pickFiles(allowMultiple: true);
    return result?.paths.whereType<String>().toList() ?? [];
  }

  void incoming() {
    if (!mounted) return;
    final recent = m.history.firstOrNull;
    if (recent != null && recent['id'] != lastFinished) {
      lastFinished = recent['id'];
      if (seenHistory) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (!recent['outgoing'] && recent['status'] == 'done')
            browser.currentState?.reload();
          final message =
              "${recent['title']} · ${labels[recent['status']]} ${recent['detail']}";
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(message),
              action: SnackBarAction(
                  label: '查看', onPressed: () => setState(() => page = 2))));
        });
      }
    }
    seenHistory = true;
    prompts.removeWhere((key) => !m.tasks.any((t) => promptKey(t) == key));
    if (showing) return;
    for (final t in m.tasks) {
      final status = t['status'];
      if (!['code', 'confirm'].contains(status)) continue;
      final key = promptKey(t);
      if (prompts.add(key)) {
        showing = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (mounted && m.tasks.any((item) => promptKey(item) == key)) {
            await run(() => answer(t));
          }
          showing = false;
          if (mounted) incoming();
        });
        break;
      }
    }
  }

  Future<void> answer(RowData t) async {
    final id = t['id'];
    if (t['status'] == 'code') {
      final pass = await ask("接收请求 · ${t['peer']}", '输入发送方口令',
          secret: true, receiving: true);
      if (pass == null) {
        if (mounted) setState(() => page = 1);
        return;
      }
      if (pass.isEmpty) {
        await request('cancel', {'id': id});
        return;
      }
      await request('code', {'id': id, 'code': pass});
      return;
    }
    final names = await m.receiveEntries(id);
    if (!mounted || !m.tasks.any((item) => promptKey(item) == promptKey(t)))
      return;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ReceiveDialog(m, t, names, authorizeTree),
    );
    if (!mounted) return;
    if (accepted == false) {
      await request('cancel', {'id': id});
    } else if (accepted == true) {
      setState(() => page = 1);
      await enableBackground();
    }
  }

  Future<void> enableBackground() async {
    try {
      await m.background();
    } on PlatformException {
      toast('后台传输暂时不可用，请保持应用在前台');
    }
  }

  void navigate(Directory folder) {
    setState(() {
      page = 0;
      if ((currentFolder ?? m.home!).path != folder.path) selected = const {};
      currentFolder = folder;
    });
  }

  Future<void> renameDevice() async {
    if (m.online) {
      toast('请先关闭通道，再修改设备名称');
      return;
    }
    final value = await ask('设备名称', '局域网中显示的名称', initial: m.name);
    if (value != null && mounted && !m.online) {
      m.name = value;
      await run(m.saveSettings);
    }
  }

  Widget sidebar(ColorScheme colors) {
    final path = currentFolder?.path ?? m.home!.path;
    final shortcut = m.locations
        .where((e) => p.equals(e.path, path) ||
            (!p.equals(path, m.home!.path) && p.isWithin(e.path, path)))
        .firstOrNull;
    Widget row(String title, IconData icon, bool active, VoidCallback onTap,
        {int count = 0}) {
      return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Material(
              color: active
                  ? colors.primary.withValues(alpha: .105)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
              child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(11),
                  child: Semantics(
                      selected: active,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 15, vertical: 12),
                        child: Row(children: [
                          Icon(icon,
                              size: 21,
                              color: active
                                  ? colors.primary
                                  : colors.onSurfaceVariant),
                          const SizedBox(width: 14),
                          Expanded(
                              child: Text(title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: active
                                          ? colors.primary
                                          : colors.onSurface))),
                          if (count > 0)
                            Badge(backgroundColor: blue, label: Text('$count')),
                        ]),
                      )))));
    }

    return Container(
        width: 200,
        decoration: BoxDecoration(
            color: colors.surface,
            border: Border(right: BorderSide(color: colors.outlineVariant))),
        child: Column(children: [
          Expanded(
              child: ListView(
                  padding: const EdgeInsets.fromLTRB(13, 20, 13, 12),
                  children: [
                row(pages[0], Icons.folder_open_rounded,
                    page == 0 && shortcut == null, () {
                  if (page != 0) {
                    setState(() => page = 0);
                    return;
                  }
                  navigate(m.home!);
                }),
                for (final i in [1, 2])
                  row(pages[i], icons[i], page == i,
                      () => setState(() => page = i),
                      count: i == 1 ? m.tasks.length : 0),
                if (m.locations.isNotEmpty) ...[
                  const Padding(
                      padding:
                          EdgeInsets.symmetric(vertical: 15, horizontal: 10),
                      child: Divider()),
                  Padding(
                      padding: const EdgeInsets.fromLTRB(15, 2, 0, 12),
                      child: Text('快速访问',
                          style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontWeight: FontWeight.w500,
                              fontSize: 12))),
                  for (final link in m.locations)
                    Tooltip(
                        message: link.path,
                        child: row(
                            link.title,
                            link.icon,
                            page == 0 && shortcut == link,
                            () => navigate(Directory(link.path)))),
                ]
              ])),
          const Divider(indent: 22, endIndent: 22),
          Padding(
              padding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
              child: row(
                  '设置', icons[3], page == 3, () => setState(() => page = 3))),
        ]));
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(model);
    if (!ready)
      return Scaffold(
          body: Center(
              child: initError == null
                  ? const CircularProgressIndicator()
                  : Text(initError!)));
    final screen = MediaQuery.sizeOf(context);
    final availableHeight =
        screen.height - MediaQuery.viewInsetsOf(context).bottom;
    final wide = screen.width >= 960 && availableHeight >= 420;
    final colors = Theme.of(context).colorScheme;
    final active = m.tasks.length;
    final nav = List.generate(
        pages.length,
        (i) => NavigationDestination(
            icon: Badge(
                isLabelVisible: i == 1 && active > 0,
                label: Text('$active'),
                child: Icon(icons[i])),
            label: pages[i]));
    final tiny = availableHeight < 480;
    return Scaffold(
        appBar: AppBar(
            backgroundColor: colors.surface,
            centerTitle: false,
            scrolledUnderElevation: 0,
            toolbarHeight: tiny
                ? 48
                : wide
                    ? 62
                    : 56,
            titleSpacing: wide ? 23 : 14,
            bottom: const PreferredSize(
                preferredSize: Size.fromHeight(1), child: Divider()),
            title: Row(children: [
              Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          colors: [Color(0xff5987ff), Color(0xff2856df)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight),
                      borderRadius: BorderRadius.circular(10)),
                  child: const Icon(Icons.swap_horiz_rounded,
                      color: Colors.white, size: 27)),
              const SizedBox(width: 10),
              const Flexible(
                  child: Text('FileTrans',
                      maxLines: 1,
                      style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -.7))),
            ]),
            actions: [
              if (wide) ...[
                Tooltip(
                    message: m.online ? m.name : '${m.name} · 点击修改名称',
                    child: TextButton.icon(
                        onPressed: renameDevice,
                        style: TextButton.styleFrom(
                            foregroundColor: colors.onSurfaceVariant),
                        icon: Icon(
                            Platform.isAndroid
                                ? Icons.tablet_android
                                : Icons.computer_rounded,
                            size: 19),
                        label: ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: screen.width * .32),
                            child: Text(m.name,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13))))),
                const SizedBox(width: 10),
              ],
              if (screen.width >= 620 && m.online)
                TextButton.icon(
                    onPressed: copyAddress,
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: Text(m.address!)),
              if (wide)
                SizedBox(
                    height: 20,
                    child: VerticalDivider(
                        width: 32, color: colors.outlineVariant)),
              Text(m.online ? '通道已开启' : '通道已关闭',
                  style: TextStyle(
                      color: !m.online
                          ? colors.onSurfaceVariant
                          : colors.brightness == Brightness.dark
                              ? const Color(0xff5bdaba)
                              : const Color(0xff087a58),
                      fontSize: 13,
                      fontWeight: FontWeight.w500)),
              const SizedBox(width: 8),
              Switch(
                  activeThumbColor: Colors.white,
                  activeTrackColor: green,
                  inactiveThumbColor: colors.surface,
                  inactiveTrackColor: colors.brightness == Brightness.light
                      ? const Color(0xffb8c3d5)
                      : const Color(0xff66748d),
                  trackOutlineColor:
                      const WidgetStatePropertyAll(Colors.transparent),
                  value: m.online,
                  onChanged: busy ? null : (_) => toggle()),
              SizedBox(width: wide ? 18 : 8)
            ]),
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: page,
                height: tiny ? 50 : null,
                labelBehavior:
                    tiny ? NavigationDestinationLabelBehavior.alwaysHide : null,
                destinations: nav,
                onDestinationSelected: (i) => setState(() => page = i)),
        body: SafeArea(
            child: Column(children: [
          if (m.warning.isNotEmpty || m.error.isNotEmpty)
            Padding(
                padding: const EdgeInsets.all(8),
                child: Text(m.error.isEmpty ? m.warning : m.error,
                    maxLines: 2, overflow: TextOverflow.ellipsis)),
          Expanded(
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                if (wide) sidebar(colors),
                Expanded(
                    child: Padding(
                        padding: EdgeInsets.all(wide
                            ? 20
                            : tiny
                                ? 5
                                : 12),
                        child: LayoutBuilder(
                            builder: (_, bounds) => Column(children: [
                                  if (!wide &&
                                      !tiny &&
                                      page == 0 &&
                                      bounds.maxHeight >= 314) ...[
                                    devices(false),
                                    const SizedBox(height: 10),
                                  ],
                                  Expanded(
                                      child:
                                          IndexedStack(index: page, children: [
                                    Browser(
                                        key: browser,
                                        desk: this,
                                        folder: currentFolder ?? m.home!),
                                    queue(false),
                                    queue(true),
                                    settings(),
                                  ])),
                                ])))),
                if (wide && page == 0)
                  Padding(
                      padding: const EdgeInsets.fromLTRB(0, 20, 20, 20),
                      child: devices(true)),
              ])),
          if (active > 0 && page != 1 && !tiny)
            Material(
                color: colors.surface,
                child: InkWell(
                    onTap: () => setState(() => page = 1),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 10),
                        child: progress(m.tasks.first)))),
        ])));
  }

  void copyAddress() {
    if (!m.online) return;
    Clipboard.setData(ClipboardData(text: m.address!));
    toast('已复制本机地址');
  }
}
