/// 主控「值守」配置：一个经理 + 多个子 AI 同时干活时的运行参数。
///
/// 设计取向：默认值就给一套能用的（并发 5、各种上限 3），用户可以在设置里改；
/// 所有上限都只是为了「不让它无限给自己加活」，不是流程限制。
library;

class SupervisorConfig {
  /// 值守开关。
  ///
  /// [mode] 才是权威：
  ///  - auto：由主控模型自己判断（计划里的 supervise 字段），用户原话
  ///    “直到完成/盯着做完”这类要求也会直接打开；
  ///  - on  ：每次需求都值守；
  ///  - off ：从不值守，拆完一次性跑完（旧行为）。
  String mode;

  /// 彻底停用的硬开关（off 的另一种等价写法，保留给旧配置）。
  bool enabled;

  /// 这次要不要值守：enabled 关掉或 mode=off 时一律不值守。
  bool get allows => enabled && mode != 'off';

  /// 同层任务最大并发数（同时跑几个子 AI）。
  int concurrency;

  /// 主控自己追加任务的次数上限。
  int maxSelfAssign;

  /// 主控主动巡检（检查子任务产出）的次数上限。
  int maxReviews;

  /// 运行中额外派生新子 Agent 的数量上限。
  int maxSpawnAgents;

  /// 派生层级上限：主控=0，子 AI=1，孙 AI=2……
  int maxDepth;

  /// 打回重做的次数上限。
  int maxRedo;

  /// 空闲多久巡检一次（秒）。主控可以按自己的判断动态调整。
  int idleReviewSeconds;

  SupervisorConfig({
    this.mode = 'auto',
    this.enabled = true,
    this.concurrency = 5,
    this.maxSelfAssign = 3,
    this.maxReviews = 3,
    this.maxSpawnAgents = 3,
    this.maxDepth = 3,
    this.maxRedo = 3,
    this.idleReviewSeconds = 45,
  });

  SupervisorConfig copyWith({
    String? mode,
    bool? enabled,
    int? concurrency,
    int? maxSelfAssign,
    int? maxReviews,
    int? maxSpawnAgents,
    int? maxDepth,
    int? maxRedo,
    int? idleReviewSeconds,
  }) =>
      SupervisorConfig(
        mode: mode ?? this.mode,
        enabled: enabled ?? this.enabled,
        concurrency: concurrency ?? this.concurrency,
        maxSelfAssign: maxSelfAssign ?? this.maxSelfAssign,
        maxReviews: maxReviews ?? this.maxReviews,
        maxSpawnAgents: maxSpawnAgents ?? this.maxSpawnAgents,
        maxDepth: maxDepth ?? this.maxDepth,
        maxRedo: maxRedo ?? this.maxRedo,
        idleReviewSeconds: idleReviewSeconds ?? this.idleReviewSeconds,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode,
        'enabled': enabled,
        'concurrency': concurrency,
        'max_self_assign': maxSelfAssign,
        'max_reviews': maxReviews,
        'max_spawn_agents': maxSpawnAgents,
        'max_depth': maxDepth,
        'max_redo': maxRedo,
        'idle_review_seconds': idleReviewSeconds,
      };

  static int _int(Object? v, int fallback, {int min = 1, int max = 64}) {
    final int? n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    if (n == null) return fallback;
    return n < min ? min : (n > max ? max : n);
  }

  static const List<String> modes = <String>['auto', 'on', 'off'];

  factory SupervisorConfig.fromJson(Map<String, dynamic> json) {
    final String rawMode =
        (json['mode'] ?? '').toString().trim().toLowerCase();
    final bool enabled =
        json['enabled'] is bool ? json['enabled'] as bool : true;
    // 老配置只有 enabled：false 等价于 off。
    final String mode =
        modes.contains(rawMode) ? rawMode : (enabled ? 'auto' : 'off');
    return SupervisorConfig(
      mode: mode,
      enabled: enabled,
        concurrency: _int(json['concurrency'], 5, min: 1, max: 16),
        maxSelfAssign: _int(json['max_self_assign'], 3, min: 0, max: 50),
        maxReviews: _int(json['max_reviews'], 3, min: 0, max: 50),
        maxSpawnAgents: _int(json['max_spawn_agents'], 3, min: 0, max: 50),
        maxDepth: _int(json['max_depth'], 3, min: 1, max: 8),
        maxRedo: _int(json['max_redo'], 3, min: 0, max: 20),
      idleReviewSeconds:
          _int(json['idle_review_seconds'], 45, min: 5, max: 3600),
    );
  }
}

/// 主控在一次巡检里做的决定。
class SupervisorDecision {
  /// continue：继续等；redo：打回重做；assign：追加任务；finish：收工。
  final String action;
  final String reason;

  /// 主控觉得自己下次该隔多久再巡检（秒）；0 表示沿用原设置。
  final int nextReviewSeconds;

  /// assign 时要追加的任务；redo 时要重做的任务标题（取第一个）。
  final List<Map<String, dynamic>> tasks;
  final String redoTitle;

  const SupervisorDecision({
    this.action = 'continue',
    this.reason = '',
    this.nextReviewSeconds = 0,
    this.tasks = const <Map<String, dynamic>>[],
    this.redoTitle = '',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'action': action,
        'reason': reason,
        if (nextReviewSeconds > 0) 'next_review_seconds': nextReviewSeconds,
        if (tasks.isNotEmpty) 'tasks': tasks,
        if (redoTitle.isNotEmpty) 'redo_title': redoTitle,
      };
}
