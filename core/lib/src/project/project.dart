/// 项目模型。

class Project {
  final String id;
  final String name;
  final String rootPath;
  DateTime openedAt;
  DateTime? savedAt;

  Project({
    required this.id,
    required this.name,
    required this.rootPath,
    DateTime? openedAt,
    this.savedAt,
  }) : openedAt = openedAt ?? DateTime.now();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'root_path': rootPath,
        'opened_at': openedAt.toIso8601String(),
        'saved_at': savedAt?.toIso8601String(),
      };

  factory Project.fromJson(Map<String, dynamic> json) => Project(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        rootPath: json['root_path'] as String? ?? '',
        openedAt: DateTime.tryParse(json['opened_at'] as String? ?? '') ??
            DateTime.now(),
        savedAt: DateTime.tryParse(json['saved_at'] as String? ?? ''),
      );
}
