import 'dart:typed_data';

/// Web stub: no filesystem. Queue stays in memory; pending uploads unsupported.
class FileStore {
  static Future<String?> readText(String name) async => null;
  static Future<void> writeText(String name, String contents) async {}
  static Future<Uint8List?> readBytes(String path) async => null;
  static Future<String> savePendingUpload(String fileName, Uint8List bytes) async =>
      fileName;
}
