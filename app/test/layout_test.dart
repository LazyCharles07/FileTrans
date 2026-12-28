import 'dart:io';
import 'package:filetrans/main.dart';
import 'package:filetrans/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class OfflineTransfers extends Transfers {
  OfflineTransfers([this.fixture]);
  final Directory? fixture;

  @override
  Future<void> refresh() async {}

  @override
  Future<void> init() async {
    home = fixture ?? Directory('/filetrans-nonexistent-layout-fixture');
    destination = home!.path;
    name = 'Test device';
  }
}

class AndroidTransfers extends OfflineTransfers {
  @override
  bool get androidStorage => true;

  @override
  Future<void> init() async {
    await super.init();
    destination = autoStorage;
    history = [
      {
        'id': 'finished',
        'outgoing': false,
        'dest': 'ftopen:f/grant/Download/FileTrans/资料.pdf',
        'title': '资料.pdf',
        'peer': '192.168.1.10',
        'status': 'done',
        'total': 128,
        'done': 128,
        'detail': '',
        'stage': ''
      }
    ];
  }

  @override
  Future<void> saveSettings() async {
    notifyListeners();
  }
}

Future<void> waitForEntry(WidgetTester tester, String text) async {
  // Directory listing and stat use real file IO outside the test clock.
  for (var attempt = 0; attempt < 100; attempt++) {
    if (find.text(text).evaluate().isNotEmpty) return;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(find.text(text), findsOneWidget);
}

class Receiving extends AndroidTransfers {
  final choices = <String>[];
  bool rejectLocation = false;
  int prepared = 0;
  @override
  Future<bool> preparePicker(String id) async {
    expect(id, 'incoming');
    prepared++;
    return true;
  }

  @override
  Future<List<String>> receiveEntries(String id) async => ['样本', '样本/文件.txt'];

  @override
  Future<void> accept(String id, String dest) async {
    if (rejectLocation)
      throw PlatformException(code: 'storage', message: '授权过期');
    choices.add(dest);
  }

  void offer(int attempt) {
    tasks = [
      {
        'id': 'incoming',
        'title': '样本',
        'outgoing': false,
        'peer': '192.168.1.10',
        'status': 'confirm',
        'count': 2,
        'single_file': false,
        'total': 45,
        'done': 0,
        'attempt': attempt,
        'detail': attempt == 0 ? '' : '准备保存位置失败',
        'dest': attempt == 0 ? '' : 'fttree:token/资料',
      }
    ];
    notifyListeners();
  }
}

void main() {
  testWidgets('failed picker, cancel and destination retry keep the same offer',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final m = Receiving();
    final messenger = tester.binding.defaultBinaryMessenger;
    int opened = 0;
    messenger.setMockMethodCallHandler(platform, (call) async {
      expect(call.method, 'chooseTree');
      opened++;
      expect(m.prepared, opened);
      if (opened == 1)
        throw PlatformException(code: 'storage', message: '目录不可写');
      if (opened == 2) return null;
      return {'dest': 'fttree:token/资料', 'persistent': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    await tester.pumpWidget(ProviderScope(
        overrides: [model.overrideWith((ref) => m)], child: const FileTrans()));
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    m.offer(0);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap('选择文件夹');
    expect(find.text('目录不可写'), findsOneWidget);
    await tap('选择文件夹');
    expect(find.text('样本/文件.txt'), findsOneWidget);
    await tap('选择文件夹');
    expect(find.text('系统文件夹 · 资料'), findsOneWidget);
    m.rejectLocation = true;
    await tap('确认接收');
    expect(find.text('授权过期'), findsOneWidget);
    expect(m.choices, isEmpty);
    m.rejectLocation = false;
    await tap('确认接收');
    expect(m.choices, ['fttree:token/资料']);
    m.offer(1);
    await tester.pumpAndSettle();
    expect(find.text('准备保存位置失败').hitTestable(), findsOneWidget);
    await tap('应用内接收');
    expect(m.choices, hasLength(1));
    await tap('确认接收');
    expect(m.choices, ['fttree:token/资料', m.home!.path]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android opens shared files directly and remembers a folder',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final state = AndroidTransfers();
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(platform, (call) async {
      calls.add(call.method);
      if (call.method == 'chooseTree')
        return {'dest': 'fttree:token/Documents/FileTrans', 'persistent': true};
      if (call.method == 'usage') return [];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    await tester.pumpWidget(ProviderScope(
        overrides: [model.overrideWith((ref) => state)],
        child: const FileTrans()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史记录').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.text('导出到系统目录'), findsNothing);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('默认接收目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('授权其他文件夹'));
    await tester.pumpAndSettle();
    expect(state.destination, 'fttree:token/Documents/FileTrans');
    expect(state.androidTree, state.destination);
    expect(find.text('系统文件夹 · Documents/FileTrans'), findsOneWidget);
    await tester.tap(find.text('存储管理'));
    await tester.pumpAndSettle();
    expect(find.text('没有应用内副本'), findsOneWidget);
    expect(calls, ['view', 'chooseTree', 'usage']);
    expect(tester.takeException(), isNull);
  });

  for (final width in [360, 800, 1280]) {
    testWidgets('offline browser and navigation at width $width',
        (tester) async {
      tester.view.physicalSize = Size(width.toDouble(), 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(ProviderScope(overrides: [
        model.overrideWith((ref) => OfflineTransfers()),
      ], child: const FileTrans()));
      await tester.pumpAndSettle();
      expect(find.text('通道已关闭'), findsOneWidget);
      expect(find.text('附近设备'), findsOneWidget);
      expect(find.text('发送文件'), findsOneWidget);
      await tester.tap(find.text('传输队列').hitTestable().first);
      await tester.pumpAndSettle();
      expect(find.text('当前没有传输任务'), findsOneWidget);
      await tester.tap(find.text('浏览文件'));
      await tester.pumpAndSettle();
      expect(find.text('发送文件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('sort, filter, select and navigate a real directory',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('filetrans-browser-');
    addTearDown(() => root.deleteSync(recursive: true));
    final folder = Directory('${root.path}/Downloads')..createSync();
    File('${folder.path}/inbox.txt').writeAsStringSync('hello');
    File('${root.path}/a.txt').writeAsStringSync('abc');
    File('${root.path}/b.txt').writeAsStringSync('123456789');
    final state = OfflineTransfers(root)
      ..locations = [
        (path: folder.path, title: '下载', icon: Icons.file_download_outlined)
      ];
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(overrides: [
      model.overrideWith((ref) => state),
    ], child: const FileTrans()));
    await tester.pumpAndSettle();
    await waitForEntry(tester, '9 B');
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('a.txt'), lessThan(top('b.txt')));
    await tester.tap(find.text('大小'));
    await tester.pumpAndSettle();
    expect(top('Downloads'), lessThan(top('b.txt')));
    expect(top('b.txt'), lessThan(top('a.txt')));
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'A.TXT');
    await tester.pumpAndSettle();
    expect(find.text('找到 1 项'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 项'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('b.txt'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('已选择 3 项'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'b.txt');
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsNothing);
    await tester.tap(find.text('已选择 3 项'));
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text(root.path), findsNWidgets(3));
    await tester.tap(find.byTooltip('从清单移除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 2 项'), findsOneWidget);
    expect(File('${root.path}/a.txt').existsSync(), isTrue);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await waitForEntry(tester, 'inbox.txt');
    expect(find.text('1 项'), findsOneWidget);
    await tester.tap(find.byTooltip('返回上级'));
    await tester.pumpAndSettle();
    await waitForEntry(tester, '9 B');
    expect(top('b.txt'), lessThan(top('a.txt')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dragging a selection to a peer prompts for a code',
      (tester) async {
    final root = Directory.systemTemp.createTempSync('filetrans-drag-');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/one.txt').writeAsStringSync('one');
    File('${root.path}/two.txt').writeAsStringSync('two');
    final state = OfflineTransfers(root)
      ..address = '192.168.1.1:12345'
      ..peers = [
        {'name': 'My tablet', 'addr': '192.168.1.2:12345'}
      ];
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(overrides: [
      model.overrideWith((ref) => state),
    ], child: const FileTrans()));
    await tester.pumpAndSettle();
    await waitForEntry(tester, 'one.txt');
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    final origin = tester.getCenter(find.text('one.txt'));
    final destination = tester.getCenter(find.text('My tablet'));
    final drag = await tester.startGesture(origin);
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    await drag.moveTo(destination);
    await tester.pumpAndSettle();
    expect(find.text('松开发送'), findsOneWidget);
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('发送 2 项到\n192.168.1.2:12345'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认口令'))
            .onPressed,
        isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 2 项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online peer, address and controls survive dark layout changes',
      (tester) async {
    final state = OfflineTransfers()
      ..address = '192.168.100.100:65535'
      ..peers = [
        {
          'name': 'Very long tablet name for testing',
          'addr': '192.168.100.155:45000'
        }
      ];
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(overrides: [
      model.overrideWith((ref) => state),
    ], child: const FileTrans()));
    for (final size in [
      const Size(360, 700),
      const Size(800, 550),
      const Size(960, 640),
      const Size(1280, 720)
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('手动连接').hitTestable(), findsOneWidget);
      expect(find.text(state.address!).hitTestable(), findsOneWidget);
      expect(find.text(state.peers.single['name']), findsOneWidget);
      expect(find.text('发送文件').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
