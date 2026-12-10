/// Global SillyTavern preset pool.
///
/// Presets used to live only inside `Assistant.stCard`, which forced every
/// import to pick a target assistant up front — awkward when the user just
/// wants to keep a preset around (rikkaST keeps presets global, and SillyTavern
/// itself treats them as a shared library, not a per-character field).
///
/// This store keeps the imported presets in their own list. An assistant can
/// still override it with a preset that arrived inside its card; otherwise the
/// selected global preset is used at generation time.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sillytavern_core/sillytavern_core.dart';

class StPresetEntry {
  const StPresetEntry({required this.id, required this.name, required this.preset});

  final String id;
  final String name;
  final StPreset preset;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'preset': preset.toJson(),
  };

  static StPresetEntry? fromJson(Map<String, Object?> json) {
    final raw = json['preset'];
    if (raw is! Map) return null;
    final name = (json['name'] ?? '').toString();
    final map = Map<String, Object?>.from(raw);
    return StPresetEntry(
      id: (json['id'] ?? '').toString(),
      name: name.isEmpty ? (map['name'] ?? 'Imported').toString() : name,
      preset: StPreset.fromJson(
        map.map((key, value) => MapEntry(key, value)),
        name: name,
      ),
    );
  }
}

class StPresetStore {
  StPresetStore._();

  static final StPresetStore instance = StPresetStore._();

  static const String _kPresets = 'st_presets_v1';
  static const String _kSelected = 'st_preset_selected';


  List<StPresetEntry> _entries = const <StPresetEntry>[];
  String? _selectedId;
  bool _loaded = false;

  List<StPresetEntry> get entries => List<StPresetEntry>.unmodifiable(_entries);

  String? get selectedId => _selectedId;

  StPresetEntry? get selectedEntry {
    if (_selectedId != null) {
      for (final entry in _entries) {
        if (entry.id == _selectedId) return entry;
      }
    }
    return _entries.isEmpty ? null : _entries.first;
  }

  /// Preset to fall back to when an assistant carries none of its own.
  StPreset? get selectedPreset => selectedEntry?.preset;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kPresets);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _entries = <StPresetEntry>[
            for (final item in decoded)
              if (item is Map)
                if (StPresetEntry.fromJson(item.cast<String, Object?>())
                    case final entry?)
                  entry,
          ];
        }
      }
      final selected = prefs.getString(_kSelected);
      _selectedId = (selected == null || selected.isEmpty) ? null : selected;
    } catch (_) {
      _entries = const <StPresetEntry>[];
    }
    _loaded = true;
  }

  Future<void> add(StPresetEntry entry) async {
    await load();
    final next = <StPresetEntry>[..._entries, entry];
    _entries = next;
    _selectedId ??= entry.id;
    await _persist();
  }

  Future<void> remove(String id) async {
    await load();
    _entries = _entries.where((e) => e.id != id).toList(growable: false);
    if (_selectedId == id) {
      _selectedId = _entries.isEmpty ? null : _entries.first.id;
    }
    await _persist();
  }

  Future<void> select(String? id) async {
    await load();
    _selectedId = id;
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kPresets,
        jsonEncode(_entries.map((e) => e.toJson()).toList()),
      );
      if (_selectedId == null) {
        await prefs.remove(_kSelected);
      } else {
        await prefs.setString(_kSelected, _selectedId!);
      }
    } catch (_) {}
  }
}
