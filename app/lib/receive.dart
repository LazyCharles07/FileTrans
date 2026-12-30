part of 'main.dart';

String promptKey(RowData task) =>
    "${task['id']}/${task['status']}/${task['attempt'] ?? 0}";

class _ReceiveDialog extends StatefulWidget {
  const _ReceiveDialog(this.model, this.task, this.names, this.chooseTree);

  final Transfers model;
  final RowData task;
  final List<String> names;
  final Future<String?> Function() chooseTree;

  @override
  State<_ReceiveDialog> createState() => _ReceiveDialogState();
}

class _ReceiveDialogState extends State<_ReceiveDialog> {
  Transfers get m => widget.model;
  RowData get task => widget.task;
  String? dest;
  String? error;
  bool busy = false;
  bool legacyPickerConfirmed = false;

  @override
  void initState() {
    super.initState();
    dest = receiveLocation(task, m.history, m.destination!, m.androidTree);
    error = task['detail'] as String?;
    m.addListener(checkRequest);
  }

  @override
  void dispose() {
    m.removeListener(checkRequest);
    super.dispose();
  }

  // An old dialog must never accept or reject a newer attempt.
  bool get current => m.tasks.any((t) => promptKey(t) == promptKey(task));

  void checkRequest() {
    if (current || !mounted || busy) return;
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  void select(String path) {
    setState(() {
      dest = path;
      error = null;
    });
  }

  Future<void> perform({required bool submit}) async {
    if (busy || !current) return;
    setState(() => busy = true);
    var accepted = false;
    try {
      if (submit && dest != null) {
        await m.accept(task['id'], dest!);
        accepted = true;
        if (mounted) Navigator.pop(context, true);
      } else {
        String? path;
        if (m.androidStorage) {
          final supported = await m.preparePicker(task['id']);
          if (!mounted || !current) return;
          if (!supported && !legacyPickerConfirmed) {
            setState(() {
              legacyPickerConfirmed = true;
              error = '对方版本较旧，打开选择器可能断开。建议双方更新至 0.2.2，或再次点选继续。';
            });
            return;
          }
          path = await widget.chooseTree();
        } else {
          path = await FilePicker.platform.getDirectoryPath();
        }
        if (path != null && mounted) select(path);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e is PlatformException
              ? e.message ?? '无法使用此目录，请重新选择'
              : e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted && !accepted) {
        setState(() => busy = false);
        checkRequest();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final android = m.androidStorage;
    final private = dest == m.home!.path;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
        title: Text("接收 ${task['count']} 项 · ${size(task['total'])}"),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("来自 ${task['peer']}"),
                const SizedBox(height: 8),
                const Divider(),
                SizedBox(
                    height: (widget.names.length * 32.0).clamp(42.0, 144.0),
                    child: ListView.builder(
                        itemCount: widget.names.length,
                        itemBuilder: (_, i) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 5),
                            child: Text(widget.names[i])))),
                const Divider(),
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.folder_open_rounded),
                    title: Text(dest == null
                        ? '选择接收文件夹'
                        : android
                            ? storageLabel(dest!)
                            : displayPath(dest!)),
                    subtitle: android
                        ? Text(dest == null
                            ? '请选择本机可写的文件夹'
                            : private
                                ? '保存在应用内，导出需额外空间'
                                : '直接保存，校验通过后可打开')
                        : null,
                    trailing: const Icon(Icons.chevron_right),
                    onTap: busy ? null : () => perform(submit: false)),
                if (error?.isNotEmpty == true)
                  Text(error!,
                      style: TextStyle(color: colors.error, fontSize: 13)),
                if (android)
                  Wrap(children: [
                    if (dest != null)
                      TextButton(
                          onPressed: busy ? null : () => perform(submit: false),
                          child: const Text('重选文件夹')),
                    if (task['single_file'] == true && dest != downloads)
                      TextButton(
                          onPressed: busy ? null : () => select(downloads),
                          child: const Text('下载目录')),
                    if (m.androidTree != null && dest != m.androidTree)
                      TextButton(
                          onPressed: busy ? null : () => select(m.androidTree!),
                          child: Text(storageLabel(m.androidTree!))),
                    if (!private)
                      TextButton(
                          onPressed: busy ? null : () => select(m.home!.path),
                          child: const Text('应用内接收')),
                  ]),
                if (busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: busy ? null : () => Navigator.pop(context, false),
              child: const Text('拒绝')),
          FilledButton(
              onPressed: busy ? null : () => perform(submit: true),
              child: Text(dest == null ? '选择文件夹' : '确认接收')),
        ],
      ),
    );
  }
}
