part of 'main.dart';

extension QueueViews on _Desk {
  Widget sectionTitle(String title) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 16),
      child: Text(title,
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600)));

  Widget emptyQueue(bool history) {
    final colors = Theme.of(context).colorScheme;
    return Center(
        child: SingleChildScrollView(
            child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(
            radius: 33,
            backgroundColor: colors.primary.withValues(alpha: .09),
            child: Icon(
                history ? Icons.history_rounded : Icons.swap_vert_rounded,
                color: colors.primary,
                size: 32)),
        const SizedBox(height: 16),
        Text(history ? '还没有传输记录' : '当前没有传输任务',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        if (history)
          Text('已结束的任务会显示在这里',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13))
        else
          TextButton.icon(
              onPressed: () => navigate(currentFolder ?? m.home!),
              icon: const Icon(Icons.folder_open_rounded, size: 18),
              label: const Text('浏览文件')),
      ],
    )));
  }

  Widget progress(RowData task) {
    final total = task['total'] as int;
    final done = task['done'] as int;
    final rate = m.speeds[task['id']] ?? 0;
    final running = task['status'] == 'running';
    final complete = task['status'] == 'done';
    final remaining = running && rate > 0
        ? '   ·   ${size(rate.round())}/s   ·   剩余 ${eta((total - done) / rate)}'
        : '';
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Icon(
                task['outgoing']
                    ? Icons.north_east_rounded
                    : Icons.south_west_rounded,
                color: task['outgoing'] ? blue : green,
                size: 18),
            const SizedBox(width: 10),
            Expanded(
                child: Text(task['title'],
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600))),
            Text(labels[task['status']] ?? '',
                style: TextStyle(fontSize: 13, color: complete ? green : null)),
          ]),
          const SizedBox(height: 10),
          LinearProgressIndicator(
              value: complete
                  ? 1.0
                  : total > 0
                      ? done / total
                      : running
                          ? null
                          : 0.0,
              color: complete ? green : null,
              borderRadius: radius,
              minHeight: 5),
          const SizedBox(height: 6),
          Text('${size(done)} / ${size(total)}$remaining',
              style: const TextStyle(fontSize: 12)),
          if (running && done == 0 && total > 0)
            Text(task['outgoing'] ? '正在发送，等待对方写入首个分块' : '正在等待并写入首个分块',
                style: const TextStyle(fontSize: 12)),
          if (complete && transferSummary(task) != null)
            Text(transferSummary(task)!, style: const TextStyle(fontSize: 12)),
          if (task['status'] == 'offered' && task['detail'] == '')
            const Text('等待对方确认并准备保存位置', style: TextStyle(fontSize: 12)),
        ]);
  }

  Widget queue(bool history) {
    final records = history ? m.history : m.tasks;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      sectionTitle(history ? '历史记录' : '传输队列'),
      Expanded(
          child: records.isEmpty
              ? emptyQueue(history)
              : ListView.separated(
                  itemCount: records.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (ctx, i) {
                    final t = records[i];
                    final id = t['id'];
                    final dest =
                        m.exportedFolders[t['dest']] ?? t['dest'] as String;
                    final sender = t['outgoing'] as bool;
                    return Material(
                        borderRadius: radius,
                        color: Theme.of(context).colorScheme.surface,
                        child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  progress(t),
                                  const SizedBox(height: 8),
                                  Text(t['peer'],
                                      style: const TextStyle(
                                          color: muted, fontSize: 12)),
                                  if (t['detail'] != '')
                                    SelectableText(t['detail']),
                                  if (t['status'] == 'done' && !sender)
                                    SelectableText(m.androidStorage
                                        ? storageLabel(dest)
                                        : t['dest']),
                                  Wrap(spacing: 8, children: [
                                    if (!history) ...[
                                      if (t['status'] == 'queued' &&
                                          t['order'] > 1)
                                        TextButton.icon(
                                            icon: const Icon(
                                                Icons.vertical_align_top),
                                            onPressed: () => run(() async {
                                                  await request(
                                                      'prioritize', {'id': id});
                                                }),
                                            label: const Text('移到队首')),
                                      if (['code', 'confirm']
                                          .contains(t['status']))
                                        TextButton(
                                            onPressed: () {
                                              prompts.remove(promptKey(t));
                                              incoming();
                                              WidgetsBinding.instance
                                                  .scheduleFrame();
                                            },
                                            child: const Text('处理请求'))
                                      else
                                        TextButton.icon(
                                            icon:
                                                const Icon(Icons.pause_rounded),
                                            onPressed: () => run(() async {
                                                  await request(
                                                      'pause', {'id': id});
                                                }),
                                            label: const Text('暂停')),
                                      TextButton.icon(
                                          icon: const Icon(Icons.close),
                                          onPressed: () => run(() async {
                                                await request(
                                                    'cancel', {'id': id});
                                              }),
                                          label: const Text('取消')),
                                    ],
                                    if (history &&
                                        sender &&
                                        m.androidStorage &&
                                        t['status'] == 'failed' &&
                                        (t['roots'] as List)
                                            .cast<String>()
                                            .any((p) => p.startsWith('ftsrc:')))
                                      TextButton.icon(
                                          icon: const Icon(Icons.copy_outlined),
                                          label: const Text('兼容发送'),
                                          onPressed: () => run(() => sendTo(
                                              files: (t['roots'] as List)
                                                  .cast<String>(),
                                              cache: true))),
                                    if (history &&
                                        sender &&
                                        m.androidStorage &&
                                        t['status'] != 'done')
                                      TextButton(
                                          onPressed: () => run(() async {
                                                final type = await pick(
                                                    '选择原文件，内容一致时可续传',
                                                    ['选择文件', '选择文件夹']);
                                                if (type == null) return;
                                                final paths = await importFiles(
                                                    type == '选择文件夹');
                                                if (paths.isNotEmpty)
                                                  await sendTo(files: paths);
                                              }),
                                          child: const Text('重新选择')),
                                    if (history && sender)
                                      TextButton.icon(
                                          icon: const Icon(Icons.refresh),
                                          onPressed: () => run(() => sendTo(
                                              files: (t['roots'] as List)
                                                  .cast<String>())),
                                          label: Text(t['status'] == 'done'
                                              ? '再次发送'
                                              : '重新连接并续传')),
                                    if (history &&
                                        !sender &&
                                        t['status'] == 'done')
                                      TextButton.icon(
                                          icon: const Icon(Icons.folder_open),
                                          onPressed: () => run(() async {
                                                if (m.androidStorage) {
                                                  if (dest
                                                      .startsWith('ftopen:')) {
                                                    await platform.invokeMethod(
                                                        'view', {'path': dest});
                                                  } else {
                                                    await exportPrivate(
                                                        t['dest']);
                                                  }
                                                } else {
                                                  await Process.start(
                                                      'xdg-open', [t['dest']],
                                                      mode: ProcessStartMode
                                                          .detached);
                                                }
                                              }),
                                          label: Text(m.androidStorage
                                              ? (dest.startsWith('ftopen:')
                                                  ? '打开'
                                                  : '导出到系统目录')
                                              : '打开文件夹')),
                                    if (history &&
                                        !sender &&
                                        t['stage'] != '' &&
                                        t['status'] != 'done') ...[
                                      Text('请发送方用新口令再次发送，并选择相同保存位置。'
                                          '${m.androidStorage ? storageLabel(t["dest"]) : ""}'),
                                      TextButton(
                                          onPressed: () => run(() async {
                                                final answer = await pick(
                                                    '删除后需要重新传输全部内容',
                                                    ['保留进度', '删除未完成的数据']);
                                                if (answer == '删除未完成的数据') {
                                                  await request(
                                                      'discard', {'id': id});
                                                  await m.loadHistory();
                                                  toast('已清理未完成的数据');
                                                }
                                              }),
                                          child: const Text('清理临时文件')),
                                    ],
                                  ]),
                                ])));
                  })),
    ]);
  }

  Widget settings() => ListView(children: [
        sectionTitle('设置'),
        Material(
            borderRadius: radius,
            color: Theme.of(context).colorScheme.surface,
            child: Column(children: [
              ListTile(
                  leading: const Icon(Icons.devices),
                  title: const Text('设备名称'),
                  subtitle: Text(m.name),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  enabled: !m.online,
                  onTap: renameDevice),
              ListTile(
                  leading: const Icon(Icons.lan_outlined),
                  title: const Text('本机地址'),
                  subtitle: SelectableText(m.address ?? '通道已关闭')),
              ListTile(
                  leading: const Icon(Icons.folder_open),
                  title: const Text('默认接收目录'),
                  subtitle: Text(m.androidStorage
                      ? storageLabel(m.destination!)
                      : m.destination!),
                  onTap: m.androidStorage
                      ? () => run(() async {
                            final dest =
                                await chooseDestination(settings: true);
                            if (dest != null) {
                              m.destination = dest;
                              await m.saveSettings();
                            }
                          })
                      : () => run(() async {
                            final dir =
                                await FilePicker.platform.getDirectoryPath();
                            if (dir != null) {
                              m.destination = dir;
                              await m.saveSettings();
                            }
                          })),
              if (m.androidStorage)
                ListTile(
                    leading: const Icon(Icons.storage_outlined),
                    title: const Text('存储管理'),
                    subtitle: const Text('应用内接收文件、旧版导入和临时副本'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => run(manageStorage)),
              ListTile(
                  leading: const Icon(Icons.speed),
                  title: const Text('发送限速'),
                  trailing: DropdownButton<int>(
                      value: m.limit,
                      items: [
                        for (final i in [0, 2, 5, 10, 20, 50, 100])
                          DropdownMenuItem(
                              value: i,
                              child: Text(i == 0 ? '不限速' : '$i MiB/s')),
                      ],
                      onChanged: (i) => run(() async {
                            if (i != null) {
                              await request('limit', {'mib': i});
                              m.limit = i;
                              await m.saveSettings();
                            }
                          }))),
              const ListTile(
                  leading: Icon(Icons.lock_outline_rounded),
                  title: Text('一次性口令 · 加密传输'),
                  subtitle: Text('关闭通道会立即中断连接。选择相同文件并重新验证后，可恢复已校验的进度。')),
            ])),
        if (m.version.isNotEmpty)
          Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                  child: Text('FileTrans · ${m.version}',
                      style: const TextStyle(color: muted, fontSize: 12)))),
      ]);
}
