import 'package:flutter_test/flutter_test.dart';
import 'package:filetrans/model.dart';

void main() {
  test('displays binary units and transfer time', () {
    expect(size(0), '0 B');
    expect(size(4194304), '4.0 MiB');
    expect(size(1099511627776), '1.0 TiB');
    expect(eta(3.4), '4 秒');
    expect(eta(125), '2 分 5 秒');
  });
  test('transfer speed excludes previously verified bytes and old records', () {
    expect(transferSummary({'done': 123456}), isNull);
    expect(
        transferSummary(
            {'done': 90000000, 'transferred': 4194304, 'transfer_ms': 2000}),
        '本次传输 4.0 MiB · 2.0 秒 · 平均 2.0 MiB/s');
    expect(transferSummary({'transferred': 1, 'transfer_ms': 0}), isNull);
  });
  test('startup is offline', () {
    final state = Transfers();
    expect(state.online, isFalse);
    expect(state.tasks, isEmpty);
    state.dispose();
  });
}
