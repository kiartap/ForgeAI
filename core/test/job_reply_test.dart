import 'package:forgeai_core/forgeai_core.dart';
import 'package:test/test.dart';

/// 网页会话里的助手回复：用户读到的就是这段，不能按字数截。
/// 早先每段只留 500 字，长任务就变成"话没说完就没了，但任务其实成功了"。
void main() {
  test('长文本完整保留，不截断', () {
    final String long = List<String>.generate(120, (int i) => '第 $i 行：这一步做了点什么，也写了结果').join('\n');
    expect(long.length, greaterThan(1500));
    final String reply = buildJobReplyText(
      tasks: <Map<String, Object?>>[
        <String, Object?>{'title': '下载引擎', 'role': 'code'}
      ],
      results: <Map<String, Object?>>[
        <String, Object?>{'id': 't1', 'title': '下载引擎', 'text': long}
      ],
    );
    expect(reply, contains('第 0 行'));
    expect(reply, contains('第 119 行')); // 结尾必须在
    expect(reply.contains('…（这一段'), isFalse);
  });

  test('多任务按顺序拼，失败任务写错误', () {
    final String reply = buildJobReplyText(
      tasks: <Map<String, Object?>>[
        <String, Object?>{'title': 'A', 'role': 'code'},
        <String, Object?>{'title': 'B', 'role': 'test'},
      ],
      results: <Map<String, Object?>>[
        <String, Object?>{'id': '1', 'title': 'A', 'text': '改好了'},
        <String, Object?>{'id': '2', 'title': 'B', 'error': '断言失败'},
      ],
    );
    expect(reply, contains('已拆解为 2 个任务：A[code] → B[test]'));
    expect(reply, contains('✓ A：改好了'));
    expect(reply, contains('✗ B：断言失败'));
  });

  test('病态超长才收口，并指路子 Agent 详情', () {
    final String huge = 'x' * (kJobReplySoftCap + 500);
    final String reply = buildJobReplyText(
      tasks: const <Map<String, Object?>>[],
      results: <Map<String, Object?>>[
        <String, Object?>{'id': '1', 'title': 'A', 'text': huge}
      ],
    );
    expect(reply, contains('子 Agent 执行详情'));
    expect(reply.length, lessThan(huge.length));
  });

  test('取消与失败', () {
    expect(buildJobReplyText(tasks: const [], results: const [], cancelled: true), '任务已取消。');
    expect(
        buildJobReplyText(tasks: const [], results: const [], failure: '模型超时'),
        contains('模型超时'));
  });
}
