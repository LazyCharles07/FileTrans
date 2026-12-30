part of 'main.dart';

enum _Sort {
  name('名称'),
  modified('修改时间'),
  bytes('大小');

  const _Sort(this.title);
  final String title;
}

class _Item {
  _Item(this.entity) : name = p.basename(entity.path);
  final FileSystemEntity entity;
  final String name;
  late final String key = name.toLowerCase();
  bool get folder => entity is Directory;
  String get path => entity.path;
  FileStat? stat;
  int? get bytes => folder ? null : stat?.size;
  String get time {
    final dt = stat?.modified;
    if (dt == null) return '—';
    String two(int n) => n.toString().padLeft(2, '0');
    final today = DateTime.now();
    final day = DateUtils.isSameDay(dt, today)
        ? '今天'
        : '${dt.year}-${two(dt.month)}-${two(dt.day)}';
    return '$day ${two(dt.hour)}:${two(dt.minute)}';
  }
}

class Browser extends StatefulWidget {
  final _Desk desk;
  final Directory folder;
  const Browser({super.key, required this.desk, required this.folder});
  @override
  State<Browser> createState() => _Browser();
}

class _Browser extends State<Browser> {
  _Desk get d => widget.desk;
  Directory get dir => widget.folder;
  List<_Item> items = [];
  List<_Item> visible = [];
  String filter = '';
  bool grid = false, search = false, loading = true;
  _Sort order = _Sort.name;
  bool ascending = true;
  String? error;
  int anchor = -1, generation = 0;
  final scroll = ScrollController();
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  void didUpdateWidget(Browser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.folder.path == dir.path) return;
    search = false;
    filter = '';
    items = [];
    visible = [];
    error = null;
    loading = true;
    anchor = -1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) scroll.jumpTo(0);
    });
    reload();
  }

  void resetPosition() {
    anchor = -1;
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  void dispose() {
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  void sortItems() {
    items.sort((a, b) {
      if (a.folder != b.folder) return a.folder ? -1 : 1;
      final diff = switch (order) {
        _Sort.name => a.key.compareTo(b.key),
        _Sort.modified => (a.stat?.modified.millisecondsSinceEpoch ?? 0)
            .compareTo(b.stat?.modified.millisecondsSinceEpoch ?? 0),
        _Sort.bytes => (a.bytes ?? 0).compareTo(b.bytes ?? 0),
      };
      if (diff == 0) return a.name.compareTo(b.name);
      return ascending ? diff : -diff;
    });
    applyFilter();
  }

  void changeSort(_Sort value) {
    resetPosition();
    setState(() {
      ascending = value == order ? !ascending : value == _Sort.name;
      order = value;
      sortItems();
    });
  }

  void applyFilter() {
    visible = filter.isEmpty
        ? items
        : items.where((e) => e.key.contains(filter)).toList();
  }

  Future<void> reload() async {
    final current = ++generation;
    try {
      final next = await dir
          .list(followLinks: false)
          .where((e) =>
              (e is Directory || e is File) &&
              !p.basename(e.path).startsWith('.'))
          .map(_Item.new)
          .toList();
      if (!mounted || current != generation) return;
      setState(() {
        // Sorting during a metadata read must not reorder its pending work.
        items = List.of(next);
        sortItems();
        loading = false;
        error = null;
        anchor = -1;
      });
      // Show names immediately. Bound the number of pending stat calls and
      // keep their results across hover, selection and transfer progress updates.
      for (int i = 0; i < next.length; i += 64) {
        final end = (i + 64).clamp(0, next.length);
        await Future.wait(next.getRange(i, end).map((item) async {
          try {
            final stat = await item.entity.stat();
            if (stat.type != FileSystemEntityType.notFound) item.stat = stat;
          } on FileSystemException {
            // A file can disappear after listing.
          }
        }));
        if (!mounted || current != generation) return;
        if (i == 0 || end == next.length) {
          setState(() {
            if (end == next.length && order != _Sort.name) {
              sortItems();
              anchor = -1;
            }
          });
        }
      }
    } on FileSystemException catch (e) {
      if (mounted && current == generation)
        setState(() {
          items = [];
          visible = [];
          error = e.message;
          loading = false;
        });
    }
  }

  void open(Directory target) {
    if (d.m.androidStorage &&
        target.path != d.m.home!.path &&
        !p.isWithin(d.m.home!.path, target.path)) return;
    d.navigate(target);
  }

  void select(int i, {bool add = false}) {
    final paths = {...d.selected};
    final k = HardwareKeyboard.instance;
    if (k.isShiftPressed && anchor >= 0 && anchor < visible.length) {
      final bounds = [anchor, i]..sort();
      paths.addAll(
          visible.sublist(bounds.first, bounds.last + 1).map((e) => e.path));
    } else {
      anchor = i;
      if (!add && !k.isControlPressed) paths.clear();
      final path = visible[i].path;
      if (!paths.add(path)) paths.remove(path);
    }
    d.choose(paths);
  }

  void selectAll({bool remove = false}) {
    final paths = {...d.selected};
    final shown = visible.map((e) => e.path);
    if (remove) {
      paths.removeAll(shown);
    } else {
      paths.addAll(shown);
    }
    d.choose(paths);
  }

  Future<void> reviewSelection() async {
    final selection = d.selected;
    final paths = selection.toList();
    final apply = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
              return AlertDialog(
                title: Text('待发送清单 · ${paths.length} 项'),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                content: SizedBox(
                  width: 480,
                  height: (paths.length * 86.0).clamp(68.0, 360.0),
                  child: paths.isEmpty
                      ? const Center(child: Text('已移除全部项目'))
                      : ListView.builder(
                          itemCount: paths.length,
                          itemBuilder: (_, i) {
                            final path = paths[i];
                            return ListTile(
                                contentPadding: const EdgeInsets.only(left: 8),
                                title: Text(p.basename(path),
                                    style: const TextStyle(fontSize: 15)),
                                subtitle: Text(selectionLabel(path),
                                    style: const TextStyle(fontSize: 12)),
                                trailing: IconButton(
                                    tooltip: '从清单移除',
                                    icon: const Icon(
                                        Icons.remove_circle_outline_rounded),
                                    onPressed: () =>
                                        update(() => paths.removeAt(i))));
                          }),
                ),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('完成')),
                ],
              );
            }));
    if (mounted && apply == true && identical(selection, d.selected))
      d.choose(paths);
  }

  Future<void> pick(bool directory) => d.run(() async {
        final paths = await d.importFiles(directory);
        if (paths.isNotEmpty) d.choose({...d.selected, ...paths});
      });

  void toggleSearch() {
    resetPosition();
    setState(() {
      search = !search;
      filter = '';
      applyFilter();
    });
  }

  Widget breadcrumbs() {
    final home = d.m.home!.path;
    final trail = [dir];
    while (
        trail.last.path != home && trail.last.parent.path != trail.last.path) {
      if (d.m.androidStorage && !p.isWithin(home, trail.last.path)) break;
      trail.add(trail.last.parent);
    }
    String label(Directory e) => e.path == home
        ? (d.m.androidStorage ? '应用内文件' : '我的文件')
        : e.parent.path == e.path ? e.path : p.basename(e.path);
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (_, bounds) {
      final showParent = bounds.maxWidth >= 228 && trail.length > 1;
      final hidden = trail.skip(showParent ? 2 : 1);
      const arrow = Icon(Icons.chevron_right_rounded, size: 18, color: muted);
      return Row(children: [
        if (hidden.isNotEmpty && bounds.maxWidth > 115) ...[
          PopupMenuButton<Directory>(
              tooltip: '上级目录',
              icon: const Icon(Icons.more_horiz, size: 18),
              constraints: const BoxConstraints(maxWidth: 300),
              padding: EdgeInsets.zero,
              onSelected: open,
              itemBuilder: (_) => [
                    for (final e in hidden.toList().reversed)
                      PopupMenuItem(
                          value: e,
                          child:
                              Text(label(e), overflow: TextOverflow.ellipsis)),
                  ]),
          arrow,
        ],
        if (showParent) ...[
          ConstrainedBox(
              constraints: BoxConstraints(maxWidth: bounds.maxWidth * .34),
              child: TextButton(
                  style: TextButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(28, 38)),
                  onPressed: () => open(trail[1]),
                  child: Text(label(trail[1]),
                      maxLines: 1, overflow: TextOverflow.ellipsis))),
          arrow,
        ],
        Expanded(
            child: Tooltip(
                message: dir.path,
                child: Text(label(dir),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 17)))),
      ]);
    });
  }

  Widget toolbar(bool compact, bool up) {
    return Row(children: [
      if (!compact || !search)
        IconButton(
            tooltip: '返回上级',
            onPressed: up ? () => open(dir.parent) : null,
            icon: const Icon(Icons.arrow_back_rounded, size: 21)),
      if (!search) const SizedBox(width: 4),
      Expanded(
          child: search
              ? TextField(
                  autofocus: true,
                  decoration: const InputDecoration(
                      hintText: '搜索当前目录',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                  onChanged: (s) {
                    resetPosition();
                    setState(() {
                      filter = s.toLowerCase();
                      applyFilter();
                    });
                  })
              : breadcrumbs()),
      IconButton(
          tooltip: search ? '关闭搜索' : '搜索',
          onPressed: toggleSearch,
          icon: Icon(search ? Icons.close : Icons.search_rounded)),
      if (!compact || !search)
        IconButton(
            tooltip: grid ? '列表视图' : '网格视图',
            onPressed: () {
              resetPosition();
              setState(() => grid = !grid);
            },
            icon: Icon(
                grid ? Icons.view_list_outlined : Icons.grid_view_rounded,
                size: 21)),
      if (!compact)
        IconButton(
            tooltip: '刷新',
            onPressed: reload,
            icon: const Icon(Icons.refresh_rounded)),
      PopupMenuButton<String>(
          tooltip: '添加及更多操作',
          icon: const Icon(Icons.add_circle_outline_rounded, size: 22),
          onSelected: (s) {
            if (s == 'all') {
              selectAll();
              return;
            }
            if (s == 'refresh') {
              reload();
              return;
            }
            if (s == 'home') {
              open(d.m.home!);
              return;
            }
            for (final col in _Sort.values) {
              if (s == col.name) {
                changeSort(col);
                return;
              }
            }
            pick(s == 'dir');
          },
          itemBuilder: (_) => [
                const PopupMenuItem(value: 'file', child: Text('选择文件')),
                const PopupMenuItem(value: 'dir', child: Text('选择文件夹')),
                const PopupMenuItem(value: 'all', child: Text('全选')),
                if (compact)
                  const PopupMenuItem(value: 'refresh', child: Text('刷新')),
                if (dir.path != d.m.home!.path)
                  const PopupMenuItem(value: 'home', child: Text('返回我的文件')),
                if (compact || grid) ...[
                  const PopupMenuDivider(),
                  for (final col in _Sort.values)
                    PopupMenuItem(
                        value: col.name,
                        child: Text(
                            '按${col.title}排序 ${col == order ? (ascending ? "↑" : "↓") : ""}')),
                ]
              ]),
    ]);
  }

  Widget header(bool modified) {
    final count = d.selected.isEmpty
        ? 0
        : visible.where((e) => d.selected.contains(e.path)).length;
    final all = count > 0 && count == visible.length;
    final colors = Theme.of(context).colorScheme;
    Widget column(_Sort value) {
      final active = order == value;
      return InkWell(
          onTap: () => changeSort(value),
          borderRadius: BorderRadius.circular(6),
          child: Row(children: [
            Text(value.title,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: active ? colors.primary : colors.onSurfaceVariant)),
            if (active)
              Icon(
                  ascending
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  size: 15,
                  color: colors.primary),
          ]));
    }

    return Container(
        height: 39,
        margin: const EdgeInsets.only(top: 6, bottom: 3),
        decoration: BoxDecoration(
            color: colors.onSurface.withValues(alpha: .035),
            borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          SizedBox(
              width: 40,
              child: Checkbox(
                  tristate: true,
                  value: count == 0
                      ? false
                      : all
                          ? true
                          : null,
                  semanticLabel: '全选当前列表',
                  onChanged:
                      visible.isEmpty ? null : (_) => selectAll(remove: all))),
          Expanded(child: column(_Sort.name)),
          if (modified) SizedBox(width: 155, child: column(_Sort.modified)),
          SizedBox(width: 88, child: column(_Sort.bytes)),
          const SizedBox(width: 40),
        ]));
  }

  Widget item(int i, bool compact, bool modified) {
    final entry = visible[i];
    final checked = d.selected.contains(entry.path);
    final mobile = d.m.androidStorage;
    final cell = _EntryCell(
      key: ValueKey(entry.path),
      entry: entry,
      compact: compact,
      modified: modified,
      grid: grid,
      checked: checked,
      showCheckbox: mobile || d.selected.isNotEmpty,
      enter: entry.folder ? () => open(Directory(entry.path)) : null,
      tap: () {
        if (!focus.hasFocus) focus.requestFocus();
        if (entry.folder && mobile && d.selected.isEmpty) {
          open(Directory(entry.path));
          return;
        }
        select(i, add: mobile);
      },
      toggle: () => select(i, add: true),
    );
    if (mobile) return cell;
    return Draggable<Set<String>>(
        data: checked ? d.selected : {entry.path},
        feedback: Material(
            elevation: 4,
            borderRadius: radius,
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(checked ? '${d.selected.length} 项' : entry.name,
                        overflow: TextOverflow.ellipsis)))),
        child: cell);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final up = dir.parent.path != dir.path &&
        (!d.m.androidStorage || dir.path != d.m.home!.path);
    final selected = d.selected;
    final documents = selected.where((p) => p.startsWith('ftsrc:'));
    return CallbackShortcuts(
        bindings: {
          if (!search)
            const SingleActivator(LogicalKeyboardKey.keyA, control: true): () =>
                selectAll(),
          if (!search)
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                toggleSearch,
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              search ? toggleSearch() : d.choose([]),
          const SingleActivator(LogicalKeyboardKey.f5): reload,
          if (up && !search)
            const SingleActivator(LogicalKeyboardKey.backspace): () =>
                open(dir.parent),
        },
        child: Focus(
            focusNode: focus,
            autofocus: true,
            child: Material(
                color: colors.surface,
                shape: RoundedRectangleBorder(
                    borderRadius: radius,
                    side: BorderSide(color: colors.outlineVariant)),
                child: LayoutBuilder(builder: (_, space) {
                  final compact = space.maxWidth < 500;
                  final modified = space.maxWidth >= 590;
                  final short = space.maxHeight < 330;
                  final inset = compact ? 8.0 : 16.0;
                  return Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: inset,
                          vertical: short
                              ? 4
                              : compact
                                  ? 8
                                  : 12),
                      child: Column(children: [
                        toolbar(compact, up),
                        if (d.m.androidStorage &&
                            documents.isNotEmpty &&
                            space.maxHeight > 220)
                          Material(
                              borderRadius: BorderRadius.circular(10),
                              color: colors.primary.withValues(alpha: .07),
                              child: ListTile(
                                onTap: reviewSelection,
                                dense: true,
                                leading: Icon(Icons.check_circle_outline,
                                    color: colors.primary),
                                title: Text(p.basename(documents.first),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                                subtitle:
                                    Text('已选 ${documents.length} 项系统文档 · 直接读取'),
                                trailing: const Icon(Icons.expand_more_rounded),
                              )),
                        if (!compact && !grid && !short)
                          header(modified)
                        else
                          const Divider(height: 8),
                        Expanded(
                            child: visible.isEmpty
                                ? Center(
                                    child: SingleChildScrollView(
                                        child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                        Icon(Icons.folder_open_rounded,
                                            size: 48, color: colors.primary),
                                        const SizedBox(height: 12),
                                        Text(error ??
                                            (loading
                                                ? '读取中…'
                                                : search
                                                    ? '没有匹配的文件'
                                                    : d.m.androidStorage &&
                                                            dir.path ==
                                                                d.m.home!.path
                                                        ? '直存文件可在历史记录中打开'
                                                        : '文件夹为空')),
                                        if (!loading)
                                          TextButton.icon(
                                              icon: const Icon(Icons.add),
                                              onPressed: () => pick(false),
                                              label: const Text('选择文件')),
                                      ])))
                                : grid
                                    ? GridView.builder(
                                        controller: scroll,
                                        gridDelegate:
                                            const SliverGridDelegateWithMaxCrossAxisExtent(
                                                maxCrossAxisExtent: 170,
                                                mainAxisExtent: 136),
                                        itemBuilder: (_, i) =>
                                            item(i, compact, modified),
                                        itemCount: visible.length)
                                    : ListView.builder(
                                        controller: scroll,
                                        itemCount: visible.length,
                                        itemExtent: compact ? 52 : 44,
                                        itemBuilder: (_, i) =>
                                            item(i, compact, modified))),
                        if (space.maxHeight >= 124) ...[
                          Divider(height: short ? 6 : 18),
                          Row(children: [
                            if (selected.isNotEmpty)
                              IconButton(
                                  tooltip: '取消选择',
                                  onPressed: () => d.choose([]),
                                  icon: const Icon(Icons.close, size: 18)),
                            Expanded(
                                child: selected.isEmpty
                                    ? Text(
                                        filter.isEmpty
                                            ? '${visible.length} 项'
                                            : '找到 ${visible.length} 项',
                                        style: TextStyle(
                                            fontSize: 13,
                                            color: colors.onSurfaceVariant),
                                        overflow: TextOverflow.ellipsis)
                                    : Align(
                                        alignment: Alignment.centerLeft,
                                        child: Tooltip(
                                            message: '查看待发送清单',
                                            child: TextButton.icon(
                                                style: TextButton.styleFrom(
                                                    padding: const EdgeInsets.symmetric(
                                                        horizontal: 4)),
                                                onPressed: reviewSelection,
                                                iconAlignment:
                                                    IconAlignment.end,
                                                icon: const Icon(Icons.expand_less_rounded,
                                                    size: 16),
                                                label: Text('已选择 ${selected.length} 项',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(fontSize: 13)))))),
                            FilledButton.icon(
                                onPressed: () => d.run(() => d.sendTo()),
                                icon: const Icon(Icons.arrow_upward_rounded,
                                    size: 18),
                                label: const Text('发送文件')),
                          ]),
                        ],
                      ]));
                }))));
  }
}

class _EntryCell extends StatefulWidget {
  const _EntryCell(
      {super.key,
      required this.entry,
      required this.compact,
      required this.modified,
      required this.grid,
      required this.checked,
      required this.showCheckbox,
      required this.enter,
      required this.tap,
      required this.toggle});
  final _Item entry;
  final bool compact, modified, grid, checked, showCheckbox;
  final VoidCallback? enter;
  final VoidCallback tap, toggle;
  @override
  State<_EntryCell> createState() => _EntryCellState();
}

class _EntryCellState extends State<_EntryCell> {
  bool hovering = false;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final entry = widget.entry;
    final (symbol, color) = switch (p.extension(entry.name).toLowerCase()) {
      _ when entry.folder => (Icons.folder_rounded, const Color(0xff6293f9)),
      '.png' || '.jpg' || '.jpeg' || '.webp' || '.gif' => (
          Icons.image_rounded,
          green
        ),
      '.mp4' || '.mkv' || '.mov' || '.webm' => (
          Icons.movie_rounded,
          const Color(0xff9267de)
        ),
      '.zip' || '.tar' || '.gz' || '.7z' => (
          Icons.folder_zip_rounded,
          const Color(0xffe9a23b)
        ),
      '.pdf' => (Icons.picture_as_pdf_rounded, const Color(0xffed6861)),
      '.mp3' || '.flac' || '.wav' => (
          Icons.audiotrack_rounded,
          const Color(0xffda7096)
        ),
      _ => (Icons.description_rounded, muted),
    };
    final icon = Icon(symbol, color: color, size: widget.grid ? 43 : 25);
    final name = Tooltip(
        message: entry.name,
        child: Text(entry.name,
            maxLines: widget.grid ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.grid ? TextAlign.center : null,
            style: TextStyle(
                fontSize: 14,
                color: widget.checked ? colors.primary : colors.onSurface,
                fontWeight:
                    widget.checked ? FontWeight.w600 : FontWeight.w500)));
    final meta = TextStyle(
        color: colors.onSurfaceVariant,
        fontSize: 12.5,
        fontFeatures: const [FontFeature.tabularFigures()]);
    final box = SizedBox(
        width: 40,
        height: 40,
        child: hovering || widget.showCheckbox
            ? Checkbox(
                value: widget.checked,
                onChanged: (_) => widget.toggle(),
                semanticLabel: '选择 ${entry.name}')
            : null);
    return MouseRegion(
        onEnter: (_) => setState(() => hovering = true),
        onExit: (_) => setState(() => hovering = false),
        child: Material(
            color: widget.checked
                ? colors.primary.withValues(alpha: .1)
                : colors.surface,
            borderRadius: BorderRadius.circular(9),
            child: InkWell(
                borderRadius: BorderRadius.circular(9),
                hoverColor: colors.primary.withValues(alpha: .05),
                onTap: widget.tap,
                onDoubleTap: isDesktop ? widget.enter : null,
                onLongPress: widget.toggle,
                child: widget.grid
                    ? Stack(children: [
                        Center(
                            child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      icon,
                                      const SizedBox(height: 10),
                                      name
                                    ]))),
                        Positioned(top: 0, right: 0, child: box),
                      ])
                    : Row(children: [
                        box,
                        icon,
                        const SizedBox(width: 11),
                        Expanded(
                            child: Padding(
                                padding: const EdgeInsets.only(right: 10),
                                child: name)),
                        if (widget.modified)
                          SizedBox(
                              width: 155,
                              child: Text(entry.time,
                                  style: meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis)),
                        if (!widget.compact || !entry.folder)
                          SizedBox(
                              width: widget.compact ? 74 : 88,
                              child: Text(
                                  entry.bytes == null
                                      ? '—'
                                      : size(entry.bytes!),
                                  style: meta,
                                  overflow: TextOverflow.ellipsis)),
                        if (entry.folder)
                          SizedBox(
                              width: 40,
                              child: IconButton(
                                  tooltip: '打开文件夹',
                                  onPressed: widget.enter,
                                  icon: Icon(Icons.chevron_right_rounded,
                                      color: hovering ? colors.primary : muted,
                                      size: 19)))
                        else if (!widget.compact)
                          const SizedBox(width: 40),
                      ]))));
  }
}
