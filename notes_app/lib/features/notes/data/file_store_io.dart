import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

class FileStore {
  static Future<String?> readText(String name) async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File(p.join(dir.path, name));
      if (await f.exists()) return await f.readAsString();
    } catch (_) {}
    return null;
  }

  static Future<void> writeText(String name, String contents) async {
    try {
      final dir = await getApplicationSupportDirectory();
      await File(p.join(dir.path, name)).writeAsString(contents);
    } catch (_) {}
  }

  static Future<Uint8List?> readBytes(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) return await f.readAsBytes();
    } catch (_) {}
    return null;
  }

  static Future<String> savePendingUpload(String fileName, Uint8List bytes) async {
    final dir = await getApplicationSupportDirectory();
    final pending = Directory(p.join(dir.path, 'pending_uploads'));
    await pending.create(recursive: true);
    final name = '${const Uuid().v4()}_${p.basename(fileName)}';
    final f = File(p.join(pending.path, name));
    await f.writeAsBytes(bytes);
    return f.path;
  }
}
