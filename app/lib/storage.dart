part of 'main.dart';

extension AndroidStorage on _Desk {
  Future<String?> authorizeTree({bool settings = false}) async {
    final grant = await platform.invokeMapMethod<String, dynamic>('chooseTree');
    final handle = grant?['dest'] as String?;
    if (handle != null) {
      if (grant?['persistent'] != true) {
        if (settings) throw Exception('该目录只提供临时授权，请在接收时选择');
        toast('本次使用临时授权，下次可能需要重新选择原文件夹');
        return handle;
      }
      m.androidTree = handle;
      try {
        await m.saveSettings();
      } on FileSystemException {
        toast('此文件夹本次可用，无法保存为下次默认位置');
      }
    }
    return handle;
  }

  Future<String?> chooseDestination(
      {bool settings = false, bool single = false}) async {
    final tree = m.androidTree;
    const choose = '授权其他文件夹';
    final options = <String, String>{
      if (settings) storageLabel(autoStorage): autoStorage,
      if (single) storageLabel(downloads): downloads,
      if (tree != null) storageLabel(tree): tree,
      choose: '',
      '应用内 · 完成后可导出': m.home!.path,
    };
    final answer =
        await pick(settings ? '默认接收目录' : '本次保存到', options.keys.toList());
    if (answer == null) return null;
    if (answer == choose) return authorizeTree(settings: settings);
    return options[answer];
  }

  Future<bool> removePrivate(String path, {bool verified = false}) async {
    final label = verified ? '导出已通过校验' : '清理应用内副本';
    final choice = await pick(
        '$label\n${p.basename(path)}\n删除此副本后，依赖它的任务需重新选择文件。',
        ['保留副本', '删除应用内副本']);
    if (choice != '删除应用内副本') return false;
    await platform.invokeMethod('removePrivate', {'path': path});
    if (mounted) {
      if (currentFolder != null &&
          (currentFolder!.path == path ||
              p.isWithin(path, currentFolder!.path))) {
        navigate(m.home!);
      }
      choose(selected.where((e) => !p.isWithin(path, e) && e != path));
      browser.currentState?.reload();
      toast('已清理应用内副本');
    }
    return true;
  }

  Future<bool> exportPrivate(String path) async {
    final ok = await pick('导出会在系统目录再写入一份文件。校验通过后可选择删除应用内副本。', ['取消', '选择导出目录']);
    if (ok != '选择导出目录') return false;
    final exported =
        await platform.invokeMethod<String>('export', {'path': path});
    if (!mounted || exported == null) return false;
    // Remember the destination before offering to remove the private copy.
    m.exportedFolders[path] = exported;
    await m.saveSettings();
    if (!mounted) return false;
    return removePrivate(path, verified: true);
  }

  Future<void> manageStorage() async {
    final result = await platform.invokeListMethod<dynamic>('usage') ?? [];
    final items =
        result.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
              final total =
                  items.fold<int>(0, (n, e) => n + (e['bytes'] as int));
              return AlertDialog(
                title: Text('应用内文件 · ${size(total)}'),
                content: SizedBox(
                    width: 400,
                    child: SingleChildScrollView(
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          const Text('不含系统目录中的文件。未完成的接收任务请在历史记录中清理。',
                              style: TextStyle(fontSize: 13)),
                          const SizedBox(height: 12),
                          if (items.isEmpty) const Text('没有应用内副本'),
                          for (final item in items)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                  item['kind'] == 'cache'
                                      ? '兼容发送临时副本'
                                      : p.basename(item['path']),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                              subtitle: Text('${switch (item['kind']) {
                                'import' => '旧版导入',
                                'cache' => '发送缓存',
                                _ => '应用内接收'
                              }} · ${size(item['bytes'])}'),
                              trailing: item['kind'] == 'received'
                                  ? TextButton(
                                      onPressed: () => run(() async {
                                            if (await exportPrivate(
                                                    item['path']) &&
                                                ctx.mounted)
                                              update(() => items.remove(item));
                                          }),
                                      child: const Text('导出'))
                                  : IconButton(
                                      tooltip: '清理副本',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => run(() async {
                                            if (await removePrivate(
                                                    item['path']) &&
                                                ctx.mounted)
                                              update(() => items.remove(item));
                                          })),
                            ),
                        ]))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('完成'))
                ],
              );
            }));
  }
}
