import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

typedef Location = ({String title, IconData icon, String path});

/// Respect localized and relocated XDG folders. Do not create missing folders.
Future<List<Location>> desktopLocations(Directory home) async {
  const defaults = [
    ('DESKTOP', 'Desktop', '桌面', Icons.desktop_windows_outlined),
    ('DOWNLOAD', 'Downloads', '下载', Icons.file_download_outlined),
    ('DOCUMENTS', 'Documents', '文档', Icons.description_outlined),
    ('PICTURES', 'Pictures', '图片', Icons.photo_outlined),
    ('VIDEOS', 'Videos', '视频', Icons.movie_outlined),
  ];
  final locations = <Location>[];
  final seen = {home.path};
  for (final (key, fallback, title, icon) in defaults) {
    var path = p.join(home.path, fallback);
    try {
      final result = await Process.run('xdg-user-dir', [key]);
      final value = result.stdout.toString().trim();
      if (result.exitCode == 0 && p.isAbsolute(value))
        path = p.normalize(value);
    } on ProcessException {
      // Minimal installations may not include xdg-user-dirs.
    }
    if (seen.add(path) && await Directory(path).exists()) {
      locations.add((title: title, icon: icon, path: path));
    }
  }
  return locations;
}
