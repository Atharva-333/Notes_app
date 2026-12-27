import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'file_store.dart';
import 'note_model.dart';

/// Local-first cache: the notes list plus full note details (with children).
/// Stored as a single JSON document; web keeps it in memory only.
class LocalStore {
  LocalStore._();

  static const _fileName = 'notes_cache.json';
  static Map<String, dynamic>? _memory;
  static bool _loaded = false;

  static Future<Map<String, dynamic>> _load() async {
    if (_loaded && _memory != null) return _memory!;
    _loaded = true;
    if (!kIsWeb) {
      final text = await FileStore.readText(_fileName);
      if (text != null) {
        try {
          _memory = jsonDecode(text) as Map<String, dynamic>;
          return _memory!;
        } catch (_) {}
      }
    }
    _memory ??= {'notes': <dynamic>[], 'details': <String, dynamic>{}};
    return _memory!;
  }

  static Future<void> _save() async {
    if (kIsWeb || _memory == null) return;
    await FileStore.writeText(_fileName, jsonEncode(_memory));
  }

  static List<Note> _parseList(List<dynamic> raw) => raw
      .map((e) => Note.fromJson(e as Map<String, dynamic>))
      .toList();

  static Future<List<Note>> cachedNotes() async {
    final db = await _load();
    return _parseList(db['notes'] as List? ?? const []);
  }

  static Future<Note?> cachedDetail(String id) async {
    final db = await _load();
    final details = db['details'] as Map<String, dynamic>? ?? {};
    final raw = details[id];
    if (raw == null) return null;
    return Note.fromJson(Map<String, dynamic>.from(raw as Map));
  }

  static Future<void> saveNotes(List<Note> notes) async {
    final db = await _load();
    db['notes'] = notes.map((n) => n.toJson()).toList();
    await _save();
  }

  static Future<void> saveDetail(Note note) async {
    final db = await _load();
    final details =
        (db['details'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    details[note.id] = note.toJson();
    db['details'] = details;
    await _save();
  }

  static Future<void> removeDetail(String id) async {
    final db = await _load();
    final details =
        (db['details'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    details.remove(id);
    db['details'] = details;
    await _save();
  }

  /// Merge scalar field updates into both the cached list entry and detail.
  static Future<void> applyLocalUpdate(String id, Map<String, dynamic> fields) async {
    final db = await _load();
    final apiFields = Map<String, dynamic>.from(fields);

    final notes = _parseList(db['notes'] as List? ?? const []);
    final idx = notes.indexWhere((n) => n.id == id);
    if (idx >= 0) {
      final merged = Note.fromJson({...notes[idx].toJson(), ...apiFields});
      notes[idx] = merged;
      db['notes'] = notes.map((n) => n.toJson()).toList();
    }

    final details =
        (db['details'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final raw = details[id];
    if (raw != null) {
      details[id] = {...(raw as Map).cast<String, dynamic>(), ...apiFields};
    }
    db['details'] = details;
    await _save();
  }

  static Future<void> upsertCachedNote(Note note) async {
    final db = await _load();
    final notes = _parseList(db['notes'] as List? ?? const []);
    final idx = notes.indexWhere((n) => n.id == note.id);
    if (idx >= 0) {
      notes[idx] = note;
    } else {
      notes.insert(0, note);
    }
    db['notes'] = notes.map((n) => n.toJson()).toList();
    await _save();
  }

  static Future<void> removeCachedNote(String id) async {
    final db = await _load();
    final notes = _parseList(db['notes'] as List? ?? const []);
    db['notes'] = notes.where((n) => n.id != id).map((n) => n.toJson()).toList();
    await _save();
  }
}
