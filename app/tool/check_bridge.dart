import 'dart:convert';
import 'dart:io';
import 'package:filetrans/generated/api.dart' as api;
import 'package:filetrans/generated/frb_generated.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

Future<void> main(List<String> args) async {
  // Windows keeps SQLite handles open until the Dart process exits. The
  // Windows build script owns and removes the optional scratch directory.
  final db = args.length == 2
      ? Directory(args[1])
      : await Directory.systemTemp.createTemp('filetrans-check-');
  try {
    await RustLib.init(externalLibrary: ExternalLibrary.open(args.first));
    Future<dynamic> call(String op) async {
      final result = jsonDecode(await api.command(
          input: jsonEncode({
        'op': op,
        if (op == 'init') 'home': db.path,
      })));
      if (result['error'] != null) throw StateError(result['error']);
      return result['data'];
    }

    await call('init');
    final state = await call('state');
    final history = await call('history');
    if (state['local'] != null ||
        state['tasks'].isNotEmpty ||
        history.isNotEmpty) {
      throw StateError('Unexpected state: $state / $history');
    }
    await call('close');
    print('Dart → Rust OK. Initial state: $state / history: $history');
    RustLib.dispose();
  } finally {
    if (args.length == 1) await db.delete(recursive: true);
  }
}
