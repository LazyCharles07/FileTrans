import 'package:filetrans/model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const tree = 'fttree:localtoken/资料';
  const one = {'single_file': true, 'fingerprint': 'new'};
  const batch = {'single_file': false, 'fingerprint': 'new'};
  test('automatic destination requires authorization for folders', () {
    expect(receiveLocation(one, [], autoStorage, null), downloads);
    expect(receiveLocation(batch, [], autoStorage, null), isNull);
    expect(receiveLocation(batch, [], autoStorage, tree), tree);
    expect(receiveLocation(one, [], tree, tree), tree);
    expect(receiveLocation(one, [], '/private', tree), '/private');
  });

  test('resume only selects an unfinished matching receive', () {
    final partial = <String, dynamic>{
      'fingerprint': 'new',
      'dest': '/private',
      'stage': 'abc',
      'outgoing': false,
      'status': 'interrupted'
    };
    expect(receiveLocation(one, [partial], autoStorage, tree), '/private');
    for (final override in [
      {'outgoing': true},
      {'status': 'done'},
      {'stage': ''},
      {'fingerprint': 'old'}
    ]) {
      expect(
          receiveLocation(
              one,
              [
                {...partial, ...override}
              ],
              autoStorage,
              tree),
          downloads);
    }
  });

  test('storage labels never show encoded content handles', () {
    expect(storageLabel(tree), '系统文件夹 · 资料');
    expect(storageLabel('ftopen:f/private/Download/FileTrans/照片.jpg'),
        'Download/FileTrans/照片.jpg');
    expect(selectionLabel('ftsrc:t/grant/file'), contains('临时授权'));
    expect(selectionLabel('ftsrc:d/grant/file'), contains('直接读取'));
    expect(selectionLabel('/home/test/file'), '/home/test');
  });
}
