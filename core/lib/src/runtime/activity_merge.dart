/// 子 Agent 活动流的增量合并。
///
/// 子 Agent 在流式输出时会连续发出 `reasoning_start` / `reasoning_delta` /
/// `message_start` / `message_delta`，最后由完整事件 `reasoning` / `message`
/// 收尾。桌面端与网页端都只展示一个列表，所以这里统一把增量折叠成一行：
///  - `*_start` 建一行空文本；
///  - `*_delta`（携带本轮累计全文）原地覆盖同一任务、同一轮的该行；
///  - 完整事件再覆盖一次并去掉「仍在流式」标记。
///
/// 返回 true 表示列表已变化。
library;

const String _kStreamingKey = 'streaming';

/// 比较活动所属的轮次（JSON 往返后可能是 int 也可能是 String）。
bool _sameRound(Object? a, Object? b) => a?.toString() == b?.toString();

Map<String, dynamic> _copy(Map<String, dynamic> item) =>
    Map<String, dynamic>.from(item);

/// 在 [list] 里就地合并 [item]。
bool mergeActivity(List<Map<String, dynamic>> list, Map<String, dynamic> item) {
  final String kind = (item['kind'] ?? '').toString();
  String? base;
  if (kind == 'reasoning_start' || kind == 'reasoning_delta')
    base = 'reasoning';
  if (kind == 'message_start' || kind == 'message_delta') base = 'message';

  if (base != null) {
    final bool isDelta = kind.endsWith('_delta');
    final int from = (list.length - 60).clamp(0, list.length);
    for (int i = list.length - 1; i >= from; i--) {
      final Map<String, dynamic> a = list[i];
      final String k = (a['kind'] ?? '').toString();
      if (k != base && k != '${base}_start') continue;
      if (!_sameRound(a['round'], item['round'])) continue;
      if (a['task_id'] != item['task_id']) continue;
      a['kind'] = base;
      if (isDelta) a['text'] = item['text'];
      a[_kStreamingKey] = true;
      return true;
    }
    final Map<String, dynamic> row = _copy(item)
      ..['kind'] = base
      ..[_kStreamingKey] = true;
    if (!isDelta) row['text'] = '';
    list.add(row);
    return true;
  }

  // 完整事件：覆盖对应的流式行，保持列表不膨胀。
  if (kind == 'reasoning' || kind == 'message') {
    final int from = (list.length - 60).clamp(0, list.length);
    for (int i = list.length - 1; i >= from && i >= 0; i--) {
      final Map<String, dynamic> a = list[i];
      if ((a['kind'] ?? '').toString() != kind) continue;
      if (!_sameRound(a['round'], item['round'])) continue;
      if (a['task_id'] != item['task_id']) continue;
      a['text'] = item['text'];
      a.remove(_kStreamingKey);
      return true;
    }
  }

  list.add(_copy(item));
  return true;
}
