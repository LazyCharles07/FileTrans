import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:win32/win32.dart' as win;

typedef Location = ({String title, IconData icon, String path});

/// Respect localized and relocated folders. Do not create missing folders.
Future<List<Location>> desktopLocations(Directory home) async {
  final windows = Platform.isWindows ? PathProviderWindows() : null;
  final defaults = [
    (
      'DESKTOP',
      win.FOLDERID_Desktop,
      'Desktop',
      '桌面',
      Icons.desktop_windows_outlined,
    ),
    (
      'DOWNLOAD',
      win.FOLDERID_Downloads,
      'Downloads',
      '下载',
      Icons.file_download_outlined,
    ),
    (
      'DOCUMENTS',
      win.FOLDERID_Documents,
      'Documents',
      '文档',
      Icons.description_outlined,
    ),
    (
      'PICTURES',
      win.FOLDERID_Pictures,
      'Pictures',
      '图片',
      Icons.photo_outlined,
    ),
    ('VIDEOS', win.FOLDERID_Videos, 'Videos', '视频', Icons.movie_outlined),
  ];
  final locations = <Location>[];
  final seen = <String>{home.path};
  for (final (key, folder, fallback, title, icon) in defaults) {
    var path = p.join(home.path, fallback);
    if (windows != null) {
      try {
        final String? known = await windows.getPath(folder);
        path = known ?? path;
      } on PlatformException {
        // A redirected known folder can be unavailable.
      }
    } else {
      try {
        final result = await Process.run('xdg-user-dir', [key]);
        final value = result.stdout.toString().trim();
        if (result.exitCode == 0 && p.isAbsolute(value))
          path = p.normalize(value);
      } on ProcessException {
        // Minimal installations may not include xdg-user-dirs.
      }
    }
    if (!seen.any((e) => p.equals(e, path)) && await Directory(path).exists()) {
      seen.add(path);
      locations.add((title: title, icon: icon, path: path));
    }
  }
  if (windows != null) {
    // Avoid probing removable media or disconnected shares during startup.
    final drives = win.GetLogicalDrives();
    for (var i = 0; i < 26; i++) {
      if (drives & (1 << i) == 0) continue;
      final drive = String.fromCharCode(65 + i) + ':';
      locations.add((
        title: drive,
        icon: Icons.storage_rounded,
        path: '$drive\\',
      ));
    }
  }
  return locations;
}

/// Rust retains the extended prefix for IO and matching interrupted jobs.
/// Explorer and the user-facing labels use ordinary drive and UNC paths.
String displayPath(String path) {
  if (path.startsWith(r'\\?\UNC\')) return r'\\' + path.substring(8);
  if (path.startsWith(r'\\?\')) return path.substring(4);
  return path;
}

Future<void> openFolder(String path) async {
  if (!await Directory(path).exists()) throw Exception('接收目录不存在');
  if (Platform.isWindows) {
    final explorer = p.join(
      Platform.environment['SystemRoot']!,
      'explorer.exe',
    );
    await Process.start(explorer, [
      displayPath(path),
    ], mode: ProcessStartMode.detached);
  } else {
    await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
  }
}
