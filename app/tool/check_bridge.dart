import 'dart:convert';
import 'dart:io';
import 'package:filetrans/generated/api.dart' as api;
import 'package:filetrans/generated/frb_generated.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

Future<void> main(List<String> args) async {
  final db = await Directory.systemTemp.createTemp('filetrans-check-');
  try {
    await RustLib.init(externalLibrary: ExternalLibrary.open(args.single));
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
    await db.delete(recursive: true);
  }
}
