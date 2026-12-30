import 'dart:io';

import 'package:filetrans/locations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('Explorer receives ordinary drive and UNC paths', () {
    expect(displayPath(r'\\?\C:\接收\示例'), r'C:\接收\示例');
    expect(displayPath(r'\\?\UNC\host\share\资料'), r'\\host\share\资料');
    expect(displayPath('/home/a/Downloads'), '/home/a/Downloads');
  });

  test(
    'Windows shortcuts include the profile drive and existing known folders',
    () async {
      final home = Directory(Platform.environment['USERPROFILE']!);
      final locations = await desktopLocations(home);
      expect(
        locations.any((e) => p.equals(e.path, p.rootPrefix(home.path))),
        isTrue,
      );
      for (final item in locations) {
        expect(p.isAbsolute(item.path), isTrue);
        if (!p.equals(item.path, p.rootPrefix(item.path))) {
          expect(await Directory(item.path).exists(), isTrue);
        }
      }
    },
    skip: !Platform.isWindows,
  );
}
