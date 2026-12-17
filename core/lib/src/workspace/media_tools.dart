/// 截图与文件预览工具：让 Agent 能把"看到的画面"直接交给用户。
///
/// - `shot.page`：用系统里的 headless Chromium 截网页或本地 HTML 文件，
///   输出到项目 `.forgeai/shots/`，并返回一段可直接贴进回复的 Markdown。
/// - 图片路径统一用「项目内相对路径」，网页端与桌面端各自解析，
///   避免把宿主机绝对路径塞进对话。
library;

import 'dart:convert';
import 'dart:io';

import '../models/model_client.dart';
import '../plugins/agent_tool_registry.dart';
import '../runtime/cancellation.dart';
import '../security/permission_policy.dart';
import '../terminal/toolchain.dart';
import '../workspace/workspace.dart';

/// 截图输出目录（项目内相对路径）。放在 .forgeai 下，默认不纳入版本管理。
const String shotDir = '.forgeai/shots';

/// Chromium 系浏览器的候选命令名。
const List<String> _browsers = <String>[
  'chromium',
  'chromium-browser',
  'google-chrome',
  'google-chrome-stable',
  'chrome',
  'microsoft-edge',
];

/// 找可用的浏览器可执行文件；都没有时返回空串。
String findBrowser() {
  for (final String name in _browsers) {
    final String p = Toolchain.active.which(name);
    if (p.isNotEmpty) return p;
  }
  return '';
}

/// 把用户给的 target 规整成 Chromium 能打开的地址。
///
/// - `http://` / `https://` / `data:` / `file://` 原样返回；
/// - 其它一律当作项目内相对路径，转成 `file://` 绝对地址（由 workspace 做沙箱校验）。
String resolveTarget(Workspace workspace, String target) {
  final String t = target.trim();
  if (isExternalTarget(t)) return t;
  return Uri.file(workspace.repo.resolve(t)).toString();
}

void registerMediaTools(
  AgentToolRegistry registry, {
  required Workspace workspace,
  PermissionPolicy? policy,
  /// 测试用：覆盖浏览器探测（默认走系统 PATH）。
  String Function()? browserFinder,
}) {
  bool allowed(Permission p) => policy == null || policy.has(p);
  void require(Permission p) {
    if (!allowed(p)) throw StateError('permission_denied: ${p.wireName}');
  }

  // 看图片：图片只有模型主动要看时才进对话，不随消息硬塞。
  registry.registerLocal(
    name: 'img.view',
    description: '看一张图片的内容（png/jpg/webp/gif，8MB 以内）。'
        '传项目内相对路径（如 screenshots/a.png）或绝对路径。'
        '用户发来图片、你要看自己截的图、要看设计稿时用它；'
        '不看就不要调，图片进上下文会占不少 token。'
        '返回 data_url，宿主会把这张图直接交给模型。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{
          'type': 'string',
          'description': '图片路径，项目内相对路径或绝对路径',
        },
        'note': <String, dynamic>{
          'type': 'string',
          'description': '一句话说明为什么看这张图（可选，帮你自己保持目的）',
        },
      },
      'required': <String>['path'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final String raw = (args['path'] ?? '').toString().trim();
      if (raw.isEmpty) {
        throw StateError('path 不能为空，例如 {"path": "screenshots/a.png"}');
      }
      final String abs = workspace.repo.resolve(raw);
      final File file = File(abs);
      if (!file.existsSync()) {
        throw StateError(
            '图片不存在：$raw。先用 fs.list 看目录，确认路径拼对了');
      }
      final int size = file.lengthSync();
      if (size > kMaxViewImageBytes) {
        throw StateError(
            '图片 ${(size / 1024 / 1024).toStringAsFixed(1)}MB，超过 8MB 上限。'
            '用 terminal.run 压一下再读，例如 '
            'python3 -c "from PIL import Image;im=Image.open(\'$raw\');'
            'im.thumbnail((1600,1600));im.save(\'small.png\')"');
      }
      final List<int> bytes = file.readAsBytesSync();
      final String? mime = sniffImageMime(bytes);
      if (mime == null) {
        throw StateError('这不是可识别的图片格式（只支持 png/jpg/webp/gif）：$raw');
      }
      return <String, dynamic>{
        'ok': true,
        'path': _relToWorkspace(workspace, abs),
        'bytes': size,
        'mime': mime,
        'note': (args['note'] ?? '').toString(),
        'data_url': 'data:$mime;base64,${base64Encode(bytes)}',
      };
    },
  );

  registry.registerLocal(
    name: 'shot.page',
    description: '截一张图给用户看：传网页 URL 或项目内 .html 文件（如 index.html），'
        '返回保存路径和可直接贴进回复的 Markdown。用户说"截个图给我""看看长什么样"时用它。'
        '如果返回缺少浏览器，先 env.install ["chromium"] 再重试。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'target': <String, dynamic>{
          'type': 'string',
          'description': 'http(s) 网址，或项目内相对路径（如 web/index.html）',
        },
        'width': <String, dynamic>{
          'type': 'integer',
          'description': '视口宽度，默认 1280',
        },
        'height': <String, dynamic>{
          'type': 'integer',
          'description': '视口高度，默认 800',
        },
        'full_page': <String, dynamic>{
          'type': 'boolean',
          'description': '是否整页长截图（手机长图、落地页用），默认 false',
        },
        'wait_ms': <String, dynamic>{
          'type': 'integer',
          'description': '页面渲染等待毫秒，默认 1500',
        },
      },
      'required': <String>['target'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.terminal);
      final String target = (args['target'] ?? '').toString().trim();
      if (target.isEmpty) {
        return <String, dynamic>{'ok': false, 'message': 'target 不能为空'};
      }
      final String browser = (browserFinder ?? findBrowser)();
      if (browser.isEmpty) {
        return <String, dynamic>{
          'ok': false,
          'message': '环境里没有 Chromium 系浏览器，无法截图',
          'hint': '先 env.install ["chromium"]；装不上就把静态浏览器放进 '
              '${Toolchain.active.binDir.isEmpty ? '<数据目录>/bin' : Toolchain.active.binDir}',
        };
      }
      final int width = ((args['width'] as num?)?.toInt() ?? 1280).clamp(240, 4096);
      final int height = ((args['height'] as num?)?.toInt() ?? 800).clamp(240, 8192);
      final int waitMs = ((args['wait_ms'] as num?)?.toInt() ?? 1500).clamp(0, 15000);
      final bool fullPage = args['full_page'] == true;

      final String dirAbs = workspace.repo.resolve(shotDir);
      Directory(dirAbs).createSync(recursive: true);
      final String stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[:.]'), '-')
          .substring(0, 19);
      final String name = 'shot-$stamp.png';
      final String outAbs = '$dirAbs/$name';
      final String rel = '$shotDir/$name';
      final String url = resolveTarget(workspace, target);

      final List<String> cmd = <String>[
        '--headless=new',
        '--disable-gpu',
        '--no-sandbox',
        '--hide-scrollbars',
        '--force-device-scale-factor=2',
        '--window-size=$width,$height',
        '--virtual-time-budget=$waitMs',
        if (fullPage) ...<String>['--screenshot=$outAbs', '--full-page-screenshot']
        else '--screenshot=$outAbs',
        url,
      ];
      try {
        final ProcessResult r = await Process.run(browser, cmd)
            .timeout(const Duration(seconds: 45));
        final File out = File(outAbs);
        if (!out.existsSync() || out.lengthSync() == 0) {
          final String err = '${r.stderr}'.trim();
          return <String, dynamic>{
            'ok': false,
            'message': '浏览器跑完但没生成图片',
            'exit_code': r.exitCode,
            'output': err.length > 1200 ? err.substring(err.length - 1200) : err,
          };
        }
        final int bytes = out.lengthSync();
        return <String, dynamic>{
          'ok': true,
          'path': rel,
          'bytes': bytes,
          // 相对路径：网页端会改写为 /api/files/blob，桌面端直接读本地文件。
          'markdown': '![截图]($rel)',
          'message': '已截图 $rel（$bytes 字节）。把 markdown 字段原样贴进回复即可让用户看到。',
        };
      } catch (e) {
        return <String, dynamic>{'ok': false, 'message': '截图失败：$e'};
      }
    },
  );
}

/// 图片 / HTML 预览提示，注入到 Agent 的系统提示词。
const String mediaGuide = '''
看图、看页面：
- 看图：`img.view` 传图片路径，你会真的收到这张图（用户发来的图、你自己截的图、设计稿都行）。不确定图里是什么就调它，别猜；确定不需要就别调，图片很吃上下文。
- 截图：`shot.page` 传网址或项目内 .html 路径，得到 `path` 与 `markdown`；把那行 `![截图](...)` 原样写进回复，用户就能直接看到图。想自己也看一眼，接着 img.view 那张 png。
- 任何项目内图片都可以这样贴：`![说明](相对路径)`（如 `![预览](.forgeai/shots/shot.png)`），不要写宿主机绝对路径。
- 写完 HTML 页面时，在回复里给出该文件的项目内相对路径（如 `web/index.html`），客户端会渲染成可内嵌预览的卡片；不要只丢一句"已生成"。
''';

/// 把截图结果拼成给模型看的一行摘要（供工具实现之外的地方复用）。
String shotSummary(Map<String, dynamic> r) {
  if (r['ok'] != true) return '截图失败：${r['message'] ?? ''}';
  return '已生成 ${r['path']}（${r['bytes']} 字节）';
}

/// 供测试用：判断一个目标是否是外链。
bool isExternalTarget(String target) {
  final String s = target.trim().toLowerCase();
  return s.startsWith('http://') ||
      s.startsWith('https://') ||
      s.startsWith('data:') ||
      s.startsWith('file://');
}

/// 供测试用：把 file:// 地址还原成绝对路径。
String? fileUrlToPath(String url) {
  if (!url.startsWith('file://')) return null;
  final String p = Uri.parse(url).toFilePath();
  return p.isEmpty ? null : p;
}

/// 供测试用：JSON 序列化截图结果（保证 markdown 里没有多余转义）。
String shotJson(Map<String, dynamic> r) =>
    const JsonEncoder.withIndent('  ').convert(r);

/// 绝对路径压回项目内相对路径（在项目外就读原样），给模型看更好认。
String _relToWorkspace(Workspace workspace, String abs) {
  final String root =
      workspace.project.rootPath.replaceAll(RegExp(r'/+\$'), '');
  return abs.startsWith('$root/') ? abs.substring(root.length + 1) : abs;
}

/// 单张图片进上下文的上限。再大就既费 token 又没意义，让模型自己先压。
const int kMaxViewImageBytes = 8 * 1024 * 1024;

/// 按文件头判断图片类型；不是图片返回 null。
String? sniffImageMime(List<int> b) {
  bool starts(List<int> sig) {
    if (b.length < sig.length) return false;
    for (int i = 0; i < sig.length; i++) {
      if (b[i] != sig[i]) return false;
    }
    return true;
  }

  if (starts(<int>[0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts(<int>[0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (starts(<int>[0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (b.length > 12 &&
      starts(<int>[0x52, 0x49, 0x46, 0x46]) &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return 'image/webp';
  }
  return null;
}

/// img.view 的结果拆成两半：给模型的文字摘要（不含 base64）和真正的图片。
///
/// base64 如果跟着工具消息进对话，一张 1MB 的图就是几万 token 的白烧，
/// 所以图片单独走一条 user 消息，工具消息只留路径与尺寸。
class UnwrappedImageResult {
  final String text;
  final ChatImage? image;
  const UnwrappedImageResult(this.text, this.image);
}

UnwrappedImageResult unwrapImageResult({
  required bool ok,
  required Object? value,
  required String rawText,
}) {
  if (!ok || value is! Map || value['data_url'] is! String) {
    return UnwrappedImageResult(rawText, null);
  }
  final Map<String, dynamic> v = Map<String, dynamic>.from(value);
  final ChatImage image = ChatImage(
    v.remove('data_url') as String,
    path: v['path']?.toString(),
    caption: v['note']?.toString(),
  );
  return UnwrappedImageResult(
    jsonEncode(<String, dynamic>{
      ...v,
      'attached': true,
      'note': '这张图会在下一条消息里作为图片给你，不要把它当文本读',
    }),
    image,
  );
}

/// 用户附带图片时，追加在需求末尾的说明（网页端与桌面端共用同一份文案）。
String attachmentNote(List<String> paths) {
  if (paths.isEmpty) return '';
  final String list = paths.map((String p) => '- $p').join('\n');
  return '[用户附了 ${paths.length} 张图片，需要看就用 img.view 读取；用不到就别调]\n$list';
}

/// 把需求与附件说明拼成真正下发给模型的任务描述。
String requirementWithAttachments(String requirement, List<String> paths) {
  final String note = attachmentNote(paths);
  if (note.isEmpty) return requirement;
  final String head = requirement.trim();
  return head.isEmpty ? note : '$head\n\n$note';
}
