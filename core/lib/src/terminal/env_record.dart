/// 环境记录：这台机器上「Agent 给自己补过什么」的账本。
///
/// 为什么要它：装工具是一次性的，会话是短命的。换一个对话、重启一次服务，
/// 模型就不知道这台机器上已经有什么、当初是怎么装的，于是重复下载同一个二进制。
/// 所以把「装了什么、用什么命令装的、装到哪」落在数据目录里，env.list 直接带出来。
///
/// 文件：`<data-dir>/env.json`
library;

import 'dart:convert';
import 'dart:io';

/// 一条环境记录。
class EnvRecordEntry {
  /// 命令名（也是 bin 目录里的文件名），例如 `jq`、`rg`。
  final String name;

  /// 当初的安装方式（`env.install jq`、`curl -L ... -o bin/jq`）。
  final String command;

  /// 来源：apt-get / 静态二进制 URL / 手动放入。
  final String source;

  /// 备注：版本、用途、坑。
  final String note;

  final String addedAt;

  const EnvRecordEntry({
    required this.name,
    this.command = '',
    this.source = '',
    this.note = '',
    this.addedAt = '',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        if (command.isNotEmpty) 'command': command,
        if (source.isNotEmpty) 'source': source,
        if (note.isNotEmpty) 'note': note,
        if (addedAt.isNotEmpty) 'added_at': addedAt,
      };

  factory EnvRecordEntry.fromJson(Map<String, dynamic> json) => EnvRecordEntry(
        name: (json['name'] ?? '').toString().trim(),
        command: (json['command'] ?? '').toString().trim(),
        source: (json['source'] ?? '').toString().trim(),
        note: (json['note'] ?? '').toString().trim(),
        addedAt: (json['added_at'] ?? json['addedAt'] ?? '').toString().trim(),
      );
}

/// 环境记录读写。数据目录为空时退化为「只读空记录」，不炸。
class EnvRecord {
  final String dataDir;

  EnvRecord(this.dataDir);

  File? get _file {
    final String dir = dataDir.replaceAll(r'\', '/').trim();
    if (dir.isEmpty) return null;
    return File('$dir/env.json');
  }

  List<EnvRecordEntry> load() {
    final File? f = _file;
    if (f == null || !f.existsSync()) return <EnvRecordEntry>[];
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      final Object? raw = decoded is Map ? decoded['entries'] : decoded;
      if (raw is! List) return <EnvRecordEntry>[];
      final List<EnvRecordEntry> out = <EnvRecordEntry>[];
      for (final Object? e in raw) {
        if (e is! Map) continue;
        final EnvRecordEntry entry =
            EnvRecordEntry.fromJson(e.cast<String, dynamic>());
        if (entry.name.isEmpty) continue;
        out.add(entry);
      }
      return out;
    } catch (_) {
      return <EnvRecordEntry>[];
    }
  }

  Future<void> _save(List<EnvRecordEntry> entries) async {
    final File? f = _file;
    if (f == null) return;
    await f.parent.create(recursive: true);
    await f.writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'entries': entries.map((EnvRecordEntry e) => e.toJson()).toList(),
      }),
      flush: true,
    );
  }

  /// 登记（同名覆盖：以最新一次安装命令为准，旧备注保留）。
  ///
  /// [binDir] 传了就顺带标出这条记录当前是否真的在 bin 里（可能被用户删了）。
  Future<List<EnvRecordEntry>> add(
    List<EnvRecordEntry> incoming, {
    String binDir = '',
  }) async {
    final List<EnvRecordEntry> entries = load();
    final String now = DateTime.now().toIso8601String();
    for (final EnvRecordEntry e in incoming) {
      if (e.name.isEmpty) continue;
      final int idx = entries.indexWhere((EnvRecordEntry x) => x.name == e.name);
      final EnvRecordEntry merged = EnvRecordEntry(
        name: e.name,
        command: e.command.isEmpty
            ? (idx >= 0 ? entries[idx].command : '')
            : e.command,
        source: e.source.isEmpty ? (idx >= 0 ? entries[idx].source : '') : e.source,
        note: e.note.isEmpty ? (idx >= 0 ? entries[idx].note : '') : e.note,
        addedAt: e.addedAt.isEmpty ? now : e.addedAt,
      );
      if (idx >= 0) {
        entries[idx] = merged;
      } else {
        entries.add(merged);
      }
    }
    await _save(entries);
    return entries;
  }

  Future<List<EnvRecordEntry>> remove(List<String> names) async {
    final List<EnvRecordEntry> entries = load()
      ..removeWhere((EnvRecordEntry e) => names.contains(e.name));
    await _save(entries);
    return entries;
  }

  /// 给模型看的视图：带上「现在还在不在 bin 里」。
  List<Map<String, dynamic>> toJsonList({String binDir = ''}) {
    final String bin = binDir.replaceAll(r'\', '/').replaceAll(RegExp(r'/+$'), '');
    return load().map((EnvRecordEntry e) {
      final bool present =
          bin.isEmpty ? false : File('$bin/${e.name}').existsSync();
      return <String, dynamic>{...e.toJson(), 'in_bin': present};
    }).toList(growable: false);
  }
}
