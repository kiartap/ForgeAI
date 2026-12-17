import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一条命令的探测结果。
class ToolStatus {
  const ToolStatus({
    required this.name,
    required this.label,
    required this.purpose,
    required this.path,
    this.version = '',
    this.alternative = '',
    this.package = '',
  });

  final String name;
  final String label;

  /// 一句话说明它在 Agent 干活时有什么用。
  final String purpose;
  final String path;
  final String version;

  /// 环境里没有时，可以拿什么替代（直接写给模型看的建议）。
  final String alternative;

  /// 发行版包名（apt/apk 通用）。
  final String package;

  bool get ok => path.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'label': label,
        'purpose': purpose,
        'ok': ok,
        'path': path,
        'version': version,
        'alternative': alternative,
        'package': package,
      };
}

/// 运行环境工具箱：探测常用命令、把额外的 bin 目录插进 PATH、
/// 以及在命令失败时给出「这个环境缺什么、怎么绕过」的提示。
///
/// 背景：容器/精简系统里经常没有 unzip、python3、node、rg 等命令，
/// 模型会反复试探甚至手写 Perl 解压。这里把"有什么、缺什么、怎么绕"变成
/// 一次探测 + 一次提示，避免模型在环境问题上瞎撞。
class Toolchain {
  Toolchain({List<String>? extraPaths, String? binDir, this.dataDir})
      : extraPaths = List<String>.unmodifiable(extraPaths ?? const <String>[]),
        binDir = binDir ?? '';

  /// 宿主启动时配置一次，工具执行时自动带上。
  static Toolchain active = Toolchain();

  final List<String> extraPaths;

  /// 数据目录下的 bin/：用户可以往里丢静态二进制，无需 root。
  final String binDir;
  final String? dataDir;

  static Toolchain configure({String? dataDir, List<String>? extraPaths}) {
    final String bin = (dataDir == null || dataDir.isEmpty)
        ? ''
        : '${dataDir.replaceAll(r'\', '/')}/bin';
    active = Toolchain(extraPaths: extraPaths, binDir: bin, dataDir: dataDir);
    return active;
  }

  /// 需要探测的命令及其用途 / 替代方案。顺序即展示顺序。
  static const List<ToolStatus> catalog = <ToolStatus>[
    ToolStatus(
      name: 'git',
      label: 'Git',
      purpose: '克隆仓库、看 diff、提交',
      path: '',
      package: 'git',
    ),
    ToolStatus(
      name: 'curl',
      label: 'curl',
      purpose: '下载文件 / 调 API',
      path: '',
      package: 'curl',
      alternative: '可以用 wget 代替',
    ),
    ToolStatus(
      name: 'wget',
      label: 'wget',
      purpose: '下载文件',
      path: '',
      package: 'wget',
      alternative: '可以用 curl -L -o 代替',
    ),
    ToolStatus(
      name: 'unzip',
      label: 'unzip',
      purpose: '解压 .zip',
      path: '',
      package: 'unzip',
      alternative: '没有 unzip 时用 python3 -m zipfile -e a.zip 目标目录；'
          'python3 也没有就用 tar -xf（部分 zip 不兼容）',
    ),
    ToolStatus(
      name: 'tar',
      label: 'tar',
      purpose: '打包 / 解压 .tar.gz',
      path: '',
      package: 'tar',
    ),
    ToolStatus(
      name: 'xz',
      label: 'xz',
      purpose: '解压 .tar.xz / .xz',
      path: '',
      package: 'xz-utils',
      alternative: '没有 xz 时用 python3 -c "import lzma,..." 解压',
    ),
    ToolStatus(
      name: 'file',
      label: 'file',
      purpose: '识别文件真实类型',
      path: '',
      package: 'file',
      alternative: '可以用 head -c 4 看魔数（PK\\x03\\x04 就是 zip）',
    ),
    ToolStatus(
      name: 'python3',
      label: 'Python 3',
      purpose: '跑脚本、解压 zip/xz、做数据处理',
      path: '',
      package: 'python3',
    ),
    ToolStatus(
      name: 'node',
      label: 'Node.js',
      purpose: '跑前端构建 / npm 工具链',
      path: '',
      package: 'nodejs',
      alternative: '没有 node 时不要硬跑 npm 脚本，改用静态产物',
    ),
    ToolStatus(
      name: 'npm',
      label: 'npm',
      purpose: '安装 JS 依赖',
      path: '',
      package: 'npm',
    ),
    ToolStatus(
      name: 'rg',
      label: 'ripgrep',
      purpose: '快速全文搜索（fs.search 的后端之一）',
      path: '',
      package: 'ripgrep',
      alternative: '可以用 grep -rn 代替',
    ),
    ToolStatus(
      name: 'jq',
      label: 'jq',
      purpose: '命令行解析 JSON',
      path: '',
      package: 'jq',
      alternative: '可以用 python3 -m json.tool 代替',
    ),
    ToolStatus(
      name: 'make',
      label: 'make',
      purpose: '跑 Makefile 构建',
      path: '',
      package: 'make',
    ),
    ToolStatus(
      name: 'gcc',
      label: 'gcc',
      purpose: '编译 C/C++ 依赖',
      path: '',
      package: 'gcc',
      alternative: '没有编译器时优先用预编译产物（release 二进制）',
    ),
    ToolStatus(
      name: 'ffmpeg',
      label: 'ffmpeg',
      purpose: '音视频转码',
      path: '',
      package: 'ffmpeg',
    ),
  ];

  /// 包管理器装不动的常见大件：给一条「下载静态二进制 → 放进 bin」的可执行路径。
  ///
  /// 为什么需要：很多运行环境没有 root、没有 sudo，或者 apt 源被裁掉，
  /// ffmpeg 这种依赖上百 MB 的包基本装不上。走静态构建既不需要 root，也不用装依赖。
  static const Map<String, Map<String, String>> staticBuilds =
      <String, Map<String, String>>{
    'ffmpeg': <String, String>{
      // 主源用 BtbN 的 GitHub 构建（实测 20MB/s，本机 12 秒下完 64MB）；
      // johnvansickle 官方静态包作备选（国内常常只有十几 KB/s，会等到超时）。
      'url':
          'https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-linux64-gpl.tar.xz',
      'fallback_url':
          'https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz',
      'note': '静态构建（GPL，含 ffmpeg/ffprobe）；主源拉不动就换 fallback_url',
      'command':
          'cd "{bin}" && curl -fL --retry 2 -o ff.tar.xz "{url}" && tar -xf ff.tar.xz '
              '&& cp ffmpeg-*/bin/ffmpeg ffmpeg-*/bin/ffprobe . 2>/dev/null '
              '|| cp ffmpeg-*-static/ffmpeg ffmpeg-*-static/ffprobe . ; '
              'rm -rf ff.tar.xz ffmpeg-master-latest-linux64-gpl ffmpeg-*-static ; '
              'chmod +x ffmpeg ffprobe',
      'fallback_command':
          'cd "{bin}" && curl -fL -o ff.tar.xz "{fallback_url}" && tar -xf ff.tar.xz '
              '&& cp ffmpeg-*-static/ffmpeg ffmpeg-*-static/ffprobe . '
              '&& rm -rf ff.tar.xz ffmpeg-*-static && chmod +x ffmpeg ffprobe',
    },
  };

  /// 把静态构建方案渲染成可直接执行的命令（bin 目录为空时用占位符）。
  static Map<String, dynamic>? staticPlan(String name) {
    final Map<String, String>? spec = staticBuilds[name];
    if (spec == null) return null;
    final String bin = active.binDir.isEmpty ? '<数据目录>/bin' : active.binDir;
    String fill(String raw) => raw
        .replaceAll('{bin}', bin)
        .replaceAll('{url}', spec['url']!)
        .replaceAll('{fallback_url}', spec['fallback_url'] ?? '');
    return <String, dynamic>{
      'name': name,
      'url': spec['url'],
      if (spec['fallback_url'] != null) 'fallback_url': spec['fallback_url'],
      'note': spec['note'],
      'command': fill(spec['command']!),
      if (spec['fallback_command'] != null)
        'fallback_command': fill(spec['fallback_command']!),
      'after': '跑通后必须 env.record 登记 $name，并核对它真的在 PATH 里（直接敲 $name -version）。',
    };
  }

  /// 从包管理器输出里认出失败类型，给出具体下一步，而不是只说"需要 root 或网络"。
  static Map<String, String> diagnoseInstall(String output, int exitCode) {
    final String o = output.toLowerCase();
    if (o.contains('unable to locate package') ||
        o.contains('no package') ||
        o.contains('has no installation candidate')) {
      return <String, String>{
        'reason': '源里没有这个包（apt 源被裁过，或缺 universe 仓库）',
        'next': '别在 apt 上重试：改用静态二进制方案，或换等价命令。',
      };
    }
    if (o.contains('sudo: not found') ||
        o.contains('sudo: command not found') ||
        o.contains('permission denied') ||
        o.contains('are you root') ||
        o.contains('must be run as root')) {
      return <String, String>{
        'reason': '没有 root，也没有可用的 sudo（容器里很常见）',
        'next': '不要再用包管理器：下载静态二进制放进 bin 目录（无需 root），'
            'chmod +x 后直接用，最后 env.record 登记。',
      };
    }
    if (o.contains('temporary failure resolving') ||
        o.contains('could not resolve') ||
        o.contains('connection timed out') ||
        o.contains('failed to fetch') ||
        o.contains('network is unreachable')) {
      return <String, String>{
        'reason': '网络不通（DNS 或代理挡住了 apt 源）',
        'next': '先确认能不能访问外网；装不了就走静态二进制，'
            '但同样需要网络——两个都不行时改用系统已有的等价命令。',
      };
    }
    if (o.contains('no space left')) {
      return <String, String>{
        'reason': '磁盘满了',
        'next': '先清理（缓存、旧构建产物）再装；大件优先考虑不用装的做法。',
      };
    }
    if (exitCode == 0) {
      return <String, String>{'reason': '成功', 'next': '直接干活'};
    }
    return <String, String>{
      'reason': '包管理器返回 $exitCode，原因不明',
      'next': '看 output 里的最后几行真实报错；仍装不上就换静态二进制或等价命令。',
    };
  }

  /// 拼进子进程的 PATH：额外目录 → 数据目录 bin → 系统 PATH。
  String get pathValue {
    final List<String> parts = <String>[];
    for (final String p in <String>[...extraPaths, binDir]) {
      if (p.trim().isEmpty) continue;
      if (!parts.contains(p)) parts.add(p);
    }
    final String sep = Platform.isWindows ? ';' : ':';
    final String sys = Platform.environment['PATH'] ?? '';
    if (sys.isNotEmpty) parts.addAll(sys.split(sep));
    return parts.join(sep);
  }

  Map<String, String> get environment => <String, String>{'PATH': pathValue};

  /// 在 PATH 里找命令（不启动进程，够快）。
  String which(String name) {
    final String sep = Platform.isWindows ? ';' : ':';
    final List<String> exts = Platform.isWindows
        ? (Platform.environment['PATHEXT'] ?? '.EXE;.BAT;.CMD').split(';')
        : const <String>[''];
    for (final String dir in pathValue.split(sep)) {
      if (dir.isEmpty) continue;
      for (final String ext in exts) {
        final File f = File('$dir${Platform.pathSeparator}$name$ext');
        try {
          if (f.existsSync()) return f.path;
        } catch (_) {
          continue;
        }
      }
    }
    return '';
  }

  /// 探测全部常用命令；[withVersion] 为 true 时并发跑 --version（慢一点但更直观）。
  Future<List<ToolStatus>> probe({bool withVersion = true}) async {
    final List<ToolStatus> out = <ToolStatus>[];
    for (final ToolStatus spec in catalog) {
      final String path = which(spec.name);
      String version = '';
      if (path.isNotEmpty && withVersion) {
        version = await _versionOf(path);
      }
      out.add(ToolStatus(
        name: spec.name,
        label: spec.label,
        purpose: spec.purpose,
        path: path,
        version: version,
        alternative: spec.alternative,
        package: spec.package,
      ));
    }
    return out;
  }

  Future<String> _versionOf(String path) async {
    for (final List<String> args in <List<String>>[
      <String>['--version'],
      <String>['-version'],
      <String>['-v'],
    ]) {
      try {
        final ProcessResult r = await Process.run(path, args)
            .timeout(const Duration(milliseconds: 1200));
        final String text = '${r.stdout}\n${r.stderr}'.trim();
        if (text.isEmpty) continue;
        final List<String> lines = text
            .split('\n')
            .map((String l) => l.trim())
            .where((String l) =>
                l.isNotEmpty &&
                !l.toLowerCase().startsWith('caution') &&
                !l.toLowerCase().startsWith('usage') &&
                !l.contains('both -n and -o'))
            .toList();
        if (lines.isEmpty) continue;
        final String first = lines.first;
        return first.length > 80 ? first.substring(0, 80) : first;
      } catch (_) {
        continue;
      }
    }
    return '';
  }

  /// 命令失败时的诊断：缺哪个命令、能拿什么替代、怎么装。
  ///
  /// 只在明显是「环境缺东西」时返回内容（exit 127 / command not found），
  /// 普通业务报错不插手。
  String hintFor(String command, int exitCode, String stderr) {
    final String s = stderr.toLowerCase();
    final bool missing = exitCode == 127 ||
        s.contains('command not found') ||
        s.contains('not found: ') ||
        s.contains('no such file or directory: ') ||
        s.contains('is not recognized as an internal');
    if (!missing) return '';
    final String head = command.trim().split(RegExp(r'[\s|&;]+')).first;
    final String base = head.contains('/') ? head.split('/').last : head;
    final ToolStatus? spec =
        catalog.where((ToolStatus t) => t.name == base).firstOrNull;
    final StringBuffer sb = StringBuffer();
    if (spec != null) {
      sb.write('环境缺少 `${spec.name}`（${spec.purpose}）。');
      if (spec.alternative.isNotEmpty) sb.write('可替代：${spec.alternative}。');
      final Map<String, dynamic>? plan = staticPlan(spec.name);
      if (plan != null) {
        sb.write('装法：没有 root 时直接用静态构建 —— '
            '`${plan['command']}`；装完把 ${spec.name} 加进 PATH 再重试。');
      } else {
        sb.write('安装：${_installHint(spec.package)}；'
            '或把静态二进制放进 ${binDir.isEmpty ? '<数据目录>/bin' : binDir} 后重试。');
      }
    } else {
      sb.write('环境里没有 `$base` 这条命令。先换等价命令，'
          '或把二进制放进 ${binDir.isEmpty ? '<数据目录>/bin' : binDir}；'
          '不要反复重试同一条命令。');
    }
    return sb.toString();
  }

  String get packageManager {
    if (which('apt-get').isNotEmpty) return 'apt-get';
    if (which('apk').isNotEmpty) return 'apk';
    if (which('dnf').isNotEmpty) return 'dnf';
    if (which('yum').isNotEmpty) return 'yum';
    return '';
  }

  String _installHint(String pkg) {
    final String pm = packageManager;
    if (pm.isEmpty) return '当前系统没有识别到包管理器，请手动安装 $pkg';
    switch (pm) {
      case 'apk':
        return 'apk add --no-cache $pkg';
      case 'dnf':
      case 'yum':
        return '$pm install -y $pkg';
      default:
        return 'sudo apt-get install -y $pkg';
    }
  }

  /// 用系统包管理器装一批命令（需要 root；失败时返回可读原因而不是抛异常）。
  Future<Map<String, dynamic>> install(List<String> packages) async {
    final String pm = packageManager;
    if (pm.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'message': '没有识别到包管理器，无法自动安装。可用 Docker 模式或在宿主机装好后重启服务。',
      };
    }
    final List<String> pkgs = <String>[];
    for (final String name in packages) {
      final ToolStatus? spec =
          catalog.where((ToolStatus t) => t.name == name).firstOrNull;
      pkgs.add(spec == null || spec.package.isEmpty ? name : spec.package);
    }
    if (pkgs.isEmpty) {
      return <String, dynamic>{'ok': false, 'message': '没有要安装的包'};
    }
    final bool root = await _isRoot();
    // 没有 root 也没有免密 sudo 时，apt 一定装不了：直接给静态二进制方案，
    // 不要先跑一次注定失败的 sudo（那会让人以为"安装坏了"）。
    if (pm == 'apt-get' && !root && !await _sudoAvailable()) {
      final Map<String, dynamic>? plan = staticPlan(packages.first);
      final List<Map<String, dynamic>> plans = <Map<String, dynamic>>[
        for (final String n in packages)
          if (staticPlan(n) != null) staticPlan(n)!,
      ];
      return <String, dynamic>{
        'ok': false,
        'needs_root': true,
        'message': '这台机器没有 root，也没有可用的 sudo，包管理器装不了。'
            '改走静态二进制：下载后放进 bin 目录即可，不需要 root。',
        'packages': pkgs,
        if (plan != null) 'static_install': plan,
        if (plans.isNotEmpty) 'static_plans': plans,
        if (plan == null)
          'next': '先找这个命令的官方静态构建（通常叫 *-linux-amd64 或 *-static），'
              '解压进 bin 目录，chmod +x，再用 env.record 登记。',
      };
    }
    final List<String> cmd;
    switch (pm) {
      case 'apk':
        cmd = <String>['apk', 'add', '--no-cache', ...pkgs];
        break;
      case 'dnf':
      case 'yum':
        cmd = <String>[pm, 'install', '-y', ...pkgs];
        break;
      default:
        cmd = <String>[
          if (!root) 'sudo',
          'apt-get',
          'install',
          '-y',
          ...pkgs,
        ];
    }
    try {
      // 运行镜像构建后清过 apt 列表，装包前先同步一次索引（失败不致命）。
      if (pm == 'apt-get') {
        try {
          await Process.run(
            cmd.first == 'sudo' ? 'sudo' : 'apt-get',
            cmd.first == 'sudo' ? <String>['apt-get', 'update'] : <String>['update'],
            environment: <String, String>{'DEBIAN_FRONTEND': 'noninteractive'},
            includeParentEnvironment: true,
          ).timeout(const Duration(minutes: 2));
        } catch (_) {}
      }
      // ffmpeg 这类大件要下上百 MB 依赖，3 分钟根本不够，给 8 分钟。
      final ProcessResult r = await Process.run(
        cmd.first,
        cmd.skip(1).toList(),
        environment: <String, String>{'DEBIAN_FRONTEND': 'noninteractive'},
        includeParentEnvironment: true,
      ).timeout(const Duration(minutes: 8));
      final String out = '${r.stdout}\n${r.stderr}'.trim();
      final Map<String, String> diag = diagnoseInstall(out, r.exitCode);
      final List<Map<String, dynamic>> plans = <Map<String, dynamic>>[
        for (final String n in packages)
          if (r.exitCode != 0 && staticPlan(n) != null) staticPlan(n)!,
      ];
      return <String, dynamic>{
        'ok': r.exitCode == 0,
        'exit_code': r.exitCode,
        'command': cmd.join(' '),
        'output': out.length > 4000 ? out.substring(out.length - 4000) : out,
        'reason': diag['reason'],
        'next': diag['next'],
        if (plans.isNotEmpty) 'static_plans': plans,
        'message': r.exitCode == 0
            ? '已安装 ${pkgs.join(', ')}'
            : '安装失败（exit ${r.exitCode}）：${diag['reason']}',
      };
    } catch (e) {
      final String msg = e.toString();
      final bool timedOut = msg.contains('TimeoutException');
      final List<Map<String, dynamic>> plans = <Map<String, dynamic>>[
        for (final String n in packages)
          if (staticPlan(n) != null) staticPlan(n)!,
      ];
      return <String, dynamic>{
        'ok': false,
        'message': timedOut
            ? '安装超时（8 分钟）：包太大或网络慢，apt 走不通，改走静态二进制。'
            : '安装失败：$msg',
        'command': cmd.join(' '),
        if (plans.isNotEmpty) 'static_plans': plans,
        'next': '不要原样重试同一条命令：换静态二进制方案，或改用系统已有的等价命令。',
      };
    }
  }

  /// 有 sudo 且免密可用（`sudo -n true` 成功）。容器里常常两者都没有。
  Future<bool> _sudoAvailable() async {
    if (Platform.isWindows) return false;
    try {
      final ProcessResult r = await Process.run(
        'sudo',
        <String>['-n', 'true'],
        includeParentEnvironment: true,
      ).timeout(const Duration(seconds: 8));
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isRoot() async {
    if (!Platform.isLinux && !Platform.isMacOS) return false;
    try {
      final ProcessResult r = await Process.run('id', <String>['-u']);
      return r.stdout.toString().trim() == '0';
    } catch (_) {
      return false;
    }
  }

  // ── 配置持久化（数据目录 toolchain.json） ─────────────────────────

  File? get _configFile {
    final String? dir = dataDir;
    if (dir == null || dir.isEmpty) return null;
    return File('$dir/toolchain.json');
  }

  static List<String> readExtraPaths(String? dataDir) {
    if (dataDir == null || dataDir.isEmpty) return const <String>[];
    final File f = File('$dataDir/toolchain.json');
    if (!f.existsSync()) return const <String>[];
    try {
      final Object? j = jsonDecode(f.readAsStringSync());
      final Object? list = j is Map ? j['extra_paths'] : null;
      if (list is! List) return const <String>[];
      return list
          .map((Object? e) => e.toString().trim())
          .where((String e) => e.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const <String>[];
    }
  }

  Future<void> saveExtraPaths(List<String> paths) async {
    final File? f = _configFile;
    if (f == null) return;
    final List<String> clean = <String>[];
    for (final String p in paths) {
      final String v = p.trim();
      if (v.isEmpty || clean.contains(v)) continue;
      clean.add(v);
    }
    await f.parent.create(recursive: true);
    await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'extra_paths': clean,
      'note': '这些目录会插到 Agent 执行命令的 PATH 最前面，用来补充系统缺失的工具',
    }));
  }
}
