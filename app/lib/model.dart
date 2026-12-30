import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'locations.dart';
import 'generated/api.dart' as native;

typedef RowData = Map<String, dynamic>;
const platform = MethodChannel('org.filetrans/native');
final isDesktop = Platform.isLinux || Platform.isWindows;
final model = ChangeNotifierProvider((ref) => Transfers());

Future<dynamic> request(String op, [RowData args = const {}]) async {
  final raw = await native.command(input: jsonEncode({'op': op, ...args}));
  final response = jsonDecode(raw) as RowData;
  if (response['error'] != null) throw Exception(response['error']);
  return response['data'];
}

const labels = {
  'queued': '队列中',
  'scanning': '正在计算校验值',
  'waiting': '等待验证',
  'offered': '等待接收',
  'preparing': '检查本地进度',
  'auth': '验证中',
  'running': '传输中',
  'checking': '校验中',
  'code': '需要口令',
  'confirm': '等待确认',
  'done': '已完成',
  'failed': '失败',
  'interrupted': '已暂停',
  'cancelled': '已取消',
};

String size(num bytes) {
  if (bytes < 1024) return '$bytes B';
  var value = bytes.toDouble();
  for (final unit in ['KiB', 'MiB', 'GiB', 'TiB']) {
    value /= 1024;
    if (value < 1024 || unit == 'TiB') {
      return '${value.toStringAsFixed(value < 100 ? 1 : 0)} $unit';
    }
  }
  return '';
}

String eta(num seconds) {
  if (seconds < 60) return '${seconds.ceil()} 秒';
  if (seconds < 3600) return '${seconds ~/ 60} 分 ${seconds.toInt() % 60} 秒';
  return '${seconds ~/ 3600} 小时 ${seconds.toInt() % 3600 ~/ 60} 分';
}

String? transferSummary(RowData task) {
  final bytes = task['transferred'] as int? ?? 0;
  final ms = task['transfer_ms'] as int? ?? 0;
  if (bytes <= 0 || ms <= 0) return null;
  final duration = ms < 1000 ? '$ms 毫秒' : '${(ms / 1000).toStringAsFixed(1)} 秒';
  final rate = ms < 100 ? '' : ' · 平均 ${size((bytes * 1000 / ms).round())}/s';
  return '本次传输 ${size(bytes)} · $duration$rate';
}

const autoStorage = 'ftauto';
const downloads = 'ftdownloads';

String storageLabel(String dest) {
  if (dest == autoStorage) return '自动 · 单文件到下载，其他到授权文件夹';
  if (dest == downloads) return 'Download/FileTrans';
  if (dest.startsWith('fttree:'))
    return '系统文件夹 · ${dest.split('/').skip(1).join('/')}';
  if (dest.startsWith('ftopen:')) return dest.split('/').skip(2).join('/');
  return '应用内 · 我的文件';
}

String selectionLabel(String path) {
  if (path.startsWith('ftsrc:t/')) return '临时授权 · 失效后需重新选择';
  if (path.startsWith('ftsrc:d/')) return '系统文件夹 · 直接读取';
  if (path.startsWith('ftsrc:')) return '系统文件 · 直接读取';
  return p.dirname(path);
}

String? receiveLocation(
    RowData task, Iterable<RowData> history, String preferred, String? tree) {
  final current = task['dest'];
  if ((task['attempt'] ?? 0) > 0 && current is String && current.isNotEmpty) {
    return current;
  }
  final hash = task['fingerprint'];
  if (hash is String && hash.isNotEmpty) {
    for (final item in history) {
      if (item['fingerprint'] == hash &&
          item['outgoing'] == false &&
          item['status'] != 'done' &&
          (item['stage'] as String?)?.isNotEmpty == true) {
        return item['dest'] as String;
      }
    }
  }
  if (preferred != autoStorage) return preferred;
  return task['single_file'] == true ? downloads : tree;
}

class Transfers extends ChangeNotifier {
  String? androidTree;
  final exportedFolders = <String, String>{};
  Directory? home;
  List<Location> locations = const [];
  String name = Platform.isAndroid ? 'Android' : Platform.localHostname;
  String? address;
  String warning = '';
  String version = '';
  String error = '';
  String? destination;
  late File preferences;
  String _last = "";
  int limit = 0;
  List<RowData> tasks = [], history = [], peers = [];
  final speeds = <String, double>{};
  final _clock = Stopwatch()..start();
  int _sample = 0;
  final _bytes = <String, int>{};
  int _round = 0;
  bool _busy = false;
  bool _disposed = false;
  Timer? _poll;

  bool get androidStorage => Platform.isAndroid;
  bool get online => address != null;

  Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    await request('init', {'home': dir.path});
    if (Platform.isAndroid) {
      home = await Directory(p.join(dir.path, 'Files')).create(recursive: true);
      name = await platform.invokeMethod<String>('name') ?? name;
      await platform.invokeMethod('configure', {'home': home!.path});
    } else {
      final homeKey = Platform.isWindows ? 'USERPROFILE' : 'HOME';
      home = Directory(Platform.environment[homeKey] ?? dir.path);
      if (isDesktop) locations = await desktopLocations(home!);
    }
    destination = Platform.isAndroid
        ? home!.path
        : (await getDownloadsDirectory())?.path ?? home!.path;
    if (!await Directory(destination!).exists()) destination = home!.path;
    if (Platform.isAndroid) destination = autoStorage;
    preferences = File(p.join(dir.path, 'preferences.json'));
    if (await preferences.exists()) {
      try {
        final values = jsonDecode(await preferences.readAsString()) as RowData;
        name = values['name'] as String;
        final path = values['dest'] as String;
        if (isDesktop && await Directory(path).exists())
          destination = path;
        if (Platform.isAndroid) {
          androidTree = values['androidTree'] as String?;
          if (values['exportedFolders'] is Map) {
            exportedFolders
                .addAll(Map<String, String>.from(values['exportedFolders']));
          }
          // v0.1 saved the private directory unconditionally. Only a v0.2
          // choice should override the new default for new transfers.
          if (values['storageVersion'] == 2 &&
              (path == home!.path ||
                  path == autoStorage ||
                  path.startsWith('fttree:'))) destination = path;
        }
        limit = values['limit'] as int;
        await request('limit', {'mib': limit});
      } on FormatException {
        await saveSettings();
      }
    }
    await refresh();
    _poll = Timer.periodic(const Duration(milliseconds: 250), (_) => refresh());
  }

  Future<void> saveSettings() async {
    final temp = File('${preferences.path}.tmp');
    await temp.writeAsString(
        jsonEncode({
          'name': name,
          'dest': destination,
          'limit': limit,
          if (Platform.isAndroid) ...{
            'storageVersion': 2,
            'androidTree': androidTree,
            'exportedFolders': exportedFolders
          }
        }),
        flush: true);
    await temp.rename(preferences.path);
    if (!_disposed) notifyListeners();
  }

  Future<void> loadHistory() async {
    history = (await request('history') as List)
        .cast<RowData>()
        .where((r) => ['done', 'failed', 'cancelled', 'interrupted']
            .contains(r['status']))
        .toList();
    if (!_disposed) notifyListeners();
  }

  Future<void> refresh() async {
    if (_busy || _disposed) return;
    _busy = true;
    try {
      final snapshot = await request('state') as RowData;
      final next = (snapshot['tasks'] as List).cast<RowData>();
      final updateHistory = tasks.length != next.length || _round++ % 8 == 0;
      final now = _clock.elapsedMilliseconds;
      if (now - _sample >= 900) {
        for (final task in next) {
          final id = task['id'] as String;
          final done = task['done'] as int;
          final previous = _bytes[id] ?? done;
          speeds[id] = (done - previous) * 1000 / (now - _sample);
          _bytes[id] = done;
        }
        _sample = now;
        speeds.removeWhere((key, _) => !next.any((t) => t['id'] == key));
        _bytes.removeWhere((key, _) => !speeds.containsKey(key));
      }
      final changed = error.isNotEmpty;
      tasks = next;
      peers = (snapshot['peers'] as List).cast<RowData>();
      address = snapshot['local'];
      warning = snapshot['warning'];
      version = snapshot['version'] ?? '';
      if (updateHistory) {
        history = (await request('history') as List)
            .cast<RowData>()
            .where((r) => ['done', 'failed', 'cancelled', 'interrupted']
                .contains(r['status']))
            .toList();
      }
      error = '';
      final signature =
          jsonEncode([snapshot, history.isEmpty ? null : history.first]);
      if (!_disposed && (changed || tasks.isNotEmpty || signature != _last)) {
        _last = signature;
        notifyListeners();
      }
    } catch (e) {
      error = e.toString();
      if (!_disposed) notifyListeners();
    } finally {
      _busy = false;
    }
  }

  Future<List<String>> receiveEntries(String id) async =>
      (await request('entries', {'id': id}) as List).cast<String>();

  Future<bool> preparePicker(String id) async =>
      await request('picker', {'id': id}) as bool;

  Future<void> accept(String id, String dest) async {
    if (androidStorage && dest.startsWith('fttree:')) {
      await platform.invokeMethod('checkDestination', {'dest': dest}).timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw Exception('目录响应超时，请重选文件夹或改用应用内接收'),
      );
    }
    await request('accept', {'id': id, 'dest': dest});
  }

  Future<void> background() async {
    if (Platform.isAndroid) await platform.invokeMethod('active');
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    super.dispose();
  }
}
