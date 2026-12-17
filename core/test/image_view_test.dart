import 'dart:convert';
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 1x1 透明 PNG。
const String _pxPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

AgentToolRegistry _reg(Workspace ws) {
  final AgentToolRegistry reg = AgentToolRegistry();
  registerMediaTools(reg, workspace: ws, policy: ws.policy);
  return reg;
}

void main() {
  late Directory tmp;
  late Workspace ws;

  Workspace makeWorkspace(String root) => Workspace(
        project: Project(id: 'p1', name: 'demo', rootPath: root),
        policy: PermissionPolicy()
          ..grant(Permission.read)
          ..grant(Permission.write),
        logger: Logger(),
        requestConfirm: (String p, String op, String d) async => true,
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('imgview');
    ws = makeWorkspace(tmp.path);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('多模态消息', () {
    test('带图时 content 变成内容块数组，纯文本保持原样', () {
      const ChatImage img = ChatImage('data:image/png;base64,AAA', path: 'a.png');
      final Map<String, dynamic> withImage =
          const ChatMessage('user', '看这张', images: <ChatImage>[img]).toJson();
      expect(withImage['content'], isA<List<dynamic>>());
      final List<dynamic> blocks = withImage['content'] as List<dynamic>;
      expect((blocks.first as Map)['type'], 'text');
      expect((blocks.last as Map)['type'], 'image_url');
      final Map<String, dynamic> imageUrl =
          (blocks.last as Map)['image_url'] as Map<String, dynamic>;
      expect(imageUrl['url'], 'data:image/png;base64,AAA');

      expect(const ChatMessage('user', '纯文本').toJson()['content'], '纯文本');
      // 系统消息即使误带图也不改结构，免得打挂不认内容块的上游。
      final Map<String, dynamic> sys =
          const ChatMessage('system', '规则', images: <ChatImage>[img]).toJson();
      expect(sys['content'], '规则');
    });

    test('fromJson 能还原内容块里的文字与图片', () {
      final ChatMessage m = ChatMessage.fromJson(<String, dynamic>{
        'role': 'user',
        'content': <dynamic>[
          <String, dynamic>{'type': 'text', 'text': '图一'},
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': 'data:image/png;base64,BBB'},
          },
        ],
      });
      expect(m.content, '图一');
      expect(m.images.single.dataUrl, 'data:image/png;base64,BBB');
    });
  });

  group('img.view', () {
    test('读 PNG 返回 data_url 与真实 mime、项目内相对路径', () async {
      File('${tmp.path}/a.png').writeAsBytesSync(base64Decode(_pxPng));
      final AgentToolRegistry reg = _reg(ws);
      final ToolInvocationResult r =
          await reg.invoke(ToolCall('c1', 'img.view', <String, dynamic>{'path': 'a.png'}));
      expect(r.ok, isTrue, reason: r.error);
      final Map<String, dynamic> v = r.value as Map<String, dynamic>;
      expect(v['mime'], 'image/png');
      expect(v['path'], 'a.png');
      expect((v['data_url'] as String).startsWith('data:image/png;base64,'), isTrue);
    });

    test('非图片文件与不存在的路径都给出可执行的错误', () async {
      File('${tmp.path}/note.txt').writeAsStringSync('hello');
      final AgentToolRegistry reg = _reg(ws);
      final ToolInvocationResult notImage =
          await reg.invoke(ToolCall('c2', 'img.view', <String, dynamic>{'path': 'note.txt'}));
      expect(notImage.ok, isFalse);
      expect(notImage.error, contains('可识别的图片格式'));
      final ToolInvocationResult missing =
          await reg.invoke(ToolCall('c3', 'img.view', <String, dynamic>{'path': 'nope.png'}));
      expect(missing.ok, isFalse);
    });

    test('工具结果里的 base64 被摘出来单独走 user 消息', () {
      final UnwrappedImageResult u = unwrapImageResult(
        ok: true,
        value: <String, dynamic>{
          'ok': true,
          'path': 'a.png',
          'mime': 'image/png',
          'bytes': 68,
          'data_url': 'data:image/png;base64,CCC',
        },
        rawText: '原始文本',
      );
      expect(u.image, isNotNull);
      expect(u.image!.path, 'a.png');
      expect(u.text.contains('base64'), isFalse);
      expect(u.text.contains('CCC'), isFalse);
      expect(jsonDecode(u.text)['attached'], isTrue);

      // 普通工具结果原样透传，不产生图片。
      final UnwrappedImageResult plain = unwrapImageResult(
        ok: false,
        value: <String, dynamic>{'data_url': 'x'},
        rawText: '失败',
      );
      expect(plain.image, isNull);
      expect(plain.text, '失败');
    });
  });
}
