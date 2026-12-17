/// 网页会话里那条"助手回复"的正文拼装。
///
/// 这里是用户实际读到的东西，所以**不能按字数截断**：
/// 早先每段只留 500 字，长任务就出现"话没说完就没了、但任务其实成功了"的错觉。
/// 真超长时留一个明确的收尾提示，让用户知道去哪看剩下的。
library;

/// 单段上限。到这里已经远超一屏，纯粹防病态输出把会话撑爆。
const int kJobReplySoftCap = 20000;

const String kJobReplyCapHint = '\n\n…（这一段超过 $kJobReplySoftCap 字已省略，完整内容见下方「子 Agent 执行详情」）';

/// 把一次需求的各任务结果拼成给用户看的回复。
///
/// [tasks] 是计划里的任务（title / role），[results] 是 taskId -> (ok, title, text, error)。
String buildJobReplyText({
  required List<Map<String, Object?>> tasks,
  required List<Map<String, Object?>> results,
  String? failure,
  bool cancelled = false,
  int softCap = kJobReplySoftCap,
}) {
  if (cancelled) return '任务已取消。';
  if (failure != null && failure.isNotEmpty) return '执行失败：$failure';
  final List<String> lines = <String>[];
  if (tasks.isNotEmpty) {
    final List<String> plan = tasks
        .map((Map<String, Object?> t) => '${t['title'] ?? '任务'}[${t['role'] ?? ''}]')
        .toList(growable: false);
    lines.add('已拆解为 ${tasks.length} 个任务：${plan.join(' → ')}');
  }
  for (final Map<String, Object?> r in results) {
    final String title = (r['title'] ?? r['id'] ?? '任务').toString();
    final String error = (r['error'] ?? '').toString().trim();
    if (error.isNotEmpty) {
      lines.add('✗ $title：$error');
      continue;
    }
    String text = (r['text'] ?? '').toString().trim();
    if (text.length > softCap) {
      text = text.substring(0, softCap) + kJobReplyCapHint;
    }
    lines.add(text.isEmpty ? '✓ $title 已完成' : '✓ $title：$text');
  }
  return lines.isEmpty ? '任务已完成。' : lines.join('\n');
}
