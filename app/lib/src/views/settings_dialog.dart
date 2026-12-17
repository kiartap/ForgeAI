import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import 'package:forgeai_core/forgeai_core.dart'
    show McpServerStatus, McpToolInfo;
import '../state/app_state.dart';
import '../state/update_service.dart';
import '../theme.dart';
import 'panels/agents_panel.dart';
import 'panels/models_panel.dart';
import 'panels/plugins_panel.dart';

/// 居中二级设置页（类 DeepSeek 设置弹层）：左侧分类导航 + 右侧内容。
/// 分类：通用 / 模型 / 子 Agent / 插件 / 更新。
class SettingsDialog extends StatefulWidget {
  final AppState state;
  final String initialTab;
  const SettingsDialog(
      {super.key, required this.state, this.initialTab = 'general'});

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<Offset> _slide;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _remoteUrl;
  final TextEditingController _remoteToken = TextEditingController();
  String _msg = '';
  String _connMsg = '';
  bool _connError = false;
  bool _connecting = false;

  String _updMsg = '';
  String? _latestTag;
  bool _hasUpdate = false;
  bool _updBusy = false;

  late String _tab;

  static const List<Map<String, dynamic>> _tabs = <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'general',
      'label': '通用',
      'icon': Icons.tune_rounded
    },
    <String, dynamic>{
      'id': 'models',
      'label': '模型',
      'icon': Icons.memory_rounded
    },
    <String, dynamic>{
      'id': 'agents',
      'label': '子 Agent',
      'icon': Icons.hub_outlined
    },
    <String, dynamic>{
      'id': 'supervisor',
      'label': '多 Agent',
      'icon': Icons.account_tree_outlined
    },
    <String, dynamic>{
      'id': 'env',
      'label': '环境',
      'icon': Icons.terminal_rounded
    },
    <String, dynamic>{
      'id': 'skills',
      'label': '技能',
      'icon': Icons.menu_book_outlined
    },
    <String, dynamic>{
      'id': 'plugins',
      'label': '插件',
      'icon': Icons.extension_outlined
    },
    <String, dynamic>{
      'id': 'mcp',
      'label': 'MCP',
      'icon': Icons.cable_rounded
    },
    <String, dynamic>{
      'id': 'update',
      'label': '更新',
      'icon': Icons.system_update_alt_rounded
    },
  ];

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 280));
    _slide = Tween<Offset>(
      begin: const Offset(0, 0.02),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward();
    _tab = widget.initialTab;
    _host = TextEditingController(text: widget.state.headlessConfig.host);
    _port = TextEditingController(text: '${widget.state.headlessConfig.port}');
    _remoteUrl = TextEditingController(text: widget.state.remoteUrl);
  }

  @override
  void dispose() {
    _anim.dispose();
    _host.dispose();
    _port.dispose();
    _remoteUrl.dispose();
    _remoteToken.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final String url = _remoteUrl.text.trim();
    final String token = _remoteToken.text.trim();
    if (url.isEmpty) {
      setState(() {
        _connMsg = '请填写服务地址，例如 http://192.168.1.10:8787';
        _connError = true;
      });
      return;
    }
    if (token.isEmpty) {
      setState(() {
        _connMsg = '请填写访问 Token';
        _connError = true;
      });
      return;
    }
    setState(() {
      _connecting = true;
      _connMsg = '正在连接…';
      _connError = false;
    });
    try {
      await widget.state.connectRemote(url, token);
      if (!mounted) return;
      _remoteToken.clear();
      setState(() {
        _connecting = false;
        _connMsg = '已连接 ${widget.state.remoteUrl}';
        _connError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _connMsg =
            '连接失败：${e.toString().replaceFirst(RegExp(r'^\w*Exception:?\s*'), '')}';
        _connError = true;
      });
    }
  }

  Future<void> _disconnect() async {
    await widget.state.disconnectRemote();
    if (!mounted) return;
    setState(() {
      _connMsg = '已断开，当前为本地模式';
      _connError = false;
    });
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _updBusy = true;
      _updMsg = '正在检查更新…';
    });
    try {
      final String tag = await UpdateService.checkLatest();
      final bool newer =
          UpdateService.compareVersions(tag, UpdateService.currentVersion) > 0;
      if (!mounted) return;
      setState(() {
        _updBusy = false;
        _latestTag = tag;
        _hasUpdate = newer;
        _updMsg = newer ? '发现新版本 $tag' : '已是最新版本（$tag）';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updBusy = false;
        _hasUpdate = false;
        _updMsg = e.toString().replaceFirst(RegExp(r'^\w*Exception:?\s*'), '');
      });
    }
  }

  Future<void> _downloadUpdate() async {
    final String? tag = _latestTag;
    if (tag == null) return;
    setState(() {
      _updBusy = true;
      _updMsg = '正在下载 $tag …';
    });
    try {
      final stage = await UpdateService.downloadAndStage(tag,
          onProgress: (int got, int total) {
        if (!mounted) return;
        final String totalText =
            total > 0 ? '/${UpdateService.prettyBytes(total)}' : '';
        setState(() {
          _updMsg = '正在下载 ${UpdateService.prettyBytes(got)}$totalText';
        });
      });
      if (!mounted) return;
      setState(() => _updMsg = '下载完成，正在启动更新程序…');
      await UpdateService.applyAndRestart(stage);
      if (!mounted) return;
      setState(() {
        _updBusy = false;
        _updMsg = '更新程序已启动：正在退出并重启…';
      });
      await Future<void>.delayed(const Duration(milliseconds: 700));
      exit(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updBusy = false;
        _updMsg =
            '更新失败：${e.toString().replaceFirst(RegExp(r'^\w*Exception:?\s*'), '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Size screen = MediaQuery.of(context).size;
    final double w = (screen.width - 72).clamp(320.0, 880.0);
    final double h = (screen.height - 96).clamp(360.0, 660.0);
    final String title = _tabs.firstWhere(
      (Map<String, dynamic> t) => t['id'] == _tab,
      orElse: () => _tabs.first,
    )['label'] as String;
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      insetPadding: EdgeInsets.zero,
      child: Align(
        alignment: Alignment.center,
        child: SlideTransition(
          position: _slide,
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              boxShadow: const <BoxShadow>[
                BoxShadow(
                    color: Color(0x3A000000),
                    blurRadius: 70,
                    offset: Offset(0, 24)),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: <Widget>[
                _navColumn(),
                Container(width: 0.6, color: AppColors.line),
                Expanded(
                  child: Column(
                    children: <Widget>[
                      SizedBox(
                        height: 52,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(22, 0, 10, 0),
                          child: Row(
                            children: <Widget>[
                              Text(
                                title,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                              ),
                              const Spacer(),
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                hoverColor: AppColors.bgHover,
                                onTap: () => Navigator.of(context).pop(),
                                child: const SizedBox(
                                  width: 32,
                                  height: 32,
                                  child: Icon(Icons.close_rounded,
                                      size: 18, color: AppColors.ink3),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(height: 0.6, color: AppColors.line),
                      Expanded(child: _body()),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _navColumn() {
    return Container(
      width: 176,
      color: AppColors.sidebar,
      padding: const EdgeInsets.fromLTRB(10, 16, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 2, 8, 12),
            child: Text(
              '设置',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
          ),
          ..._tabs.map((Map<String, dynamic> t) {
            final bool active = _tab == t['id'];
            return Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                hoverColor: AppColors.bgHover,
                onTap: () => setState(() => _tab = t['id'] as String),
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  decoration: BoxDecoration(
                    color: active ? AppColors.bgActive : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        t['icon'] as IconData,
                        size: 16,
                        color: active ? AppColors.ink : AppColors.ink3,
                      ),
                      const SizedBox(width: 9),
                      Text(
                        t['label'] as String,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              active ? FontWeight.w500 : FontWeight.w400,
                          color: active ? AppColors.ink : AppColors.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _body() {
    switch (_tab) {
      case 'models':
        return ModelsPanel(state: widget.state);
      case 'agents':
        return AgentsPanel(state: widget.state);
      case 'supervisor':
        return _supervisorTab();
      case 'env':
        return _envTab();
      case 'skills':
        return _skillsTab();
      case 'plugins':
        return PluginsPanel(state: widget.state);
      case 'mcp':
        return _mcpTab();
      case 'update':
        return _updateTab();
      default:
        return _generalTab();
    }
  }

  /// 环境：命令自检 + 环境记录。与网页端「设置 → 环境」同一份数据和同一套语义。
  Widget _envTab() {
    final AppState s = widget.state;
    final String binDir = s.envBinDir;
    final List<Map<String, dynamic>> installed =
        s.envRecord.toJsonList(binDir: binDir);
    return FutureBuilder<List<core.ToolStatus>>(
      future: s.probeTools(),
      builder: (BuildContext ctx, AsyncSnapshot<List<core.ToolStatus>> snap) {
        final List<core.ToolStatus> tools =
            snap.data ?? const <core.ToolStatus>[];
        final int okCount = tools.where((core.ToolStatus t) => t.ok).length;
        return ListView(
          children: <Widget>[
            const Text('环境自检',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink)),
            const SizedBox(height: 6),
            Text(
              snap.connectionState == ConnectionState.waiting
                  ? '正在探测本机命令…'
                  : '$okCount/${tools.length} 个命令可用。Agent 跑命令用的就是这个环境，'
                      '缺什么它会自己查、自己装，装不动就换替代做法。',
              style: const TextStyle(
                  fontSize: 12.5, color: AppColors.ink3, height: 1.7),
            ),
            const SizedBox(height: 10),
            _kv('包管理器', s.envPackageManager.isEmpty ? '未识别' : s.envPackageManager),
            _kv('可放二进制', binDir.isEmpty ? '（需数据目录）' : binDir),
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                const Text('环境记录',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink)),
                const SizedBox(width: 8),
                Text('${installed.length} 条',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.ink4)),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Agent 自己补进环境的命令都记在这（数据目录 env.json）。'
              '换会话后它调 env.list 就能看到这份账本，不用重装；'
              '“在 bin 里”表示文件确实还在。',
              style: TextStyle(
                  fontSize: 12, color: AppColors.ink4, height: 1.7),
            ),
            const SizedBox(height: 8),
            if (installed.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('还没有记录。',
                    style: TextStyle(fontSize: 12.5, color: AppColors.ink4)),
              )
            else
              ...installed.map((Map<String, dynamic> e) {
                final bool inBin = e['in_bin'] == true;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text('${e['name']}',
                                style: const TextStyle(
                                    fontSize: 12.5,
                                    fontFamily: 'monospace',
                                    color: AppColors.ink)),
                            Text(
                              '${(e['command'] ?? '').toString().isEmpty ? (e['source'] ?? '') : e['command']}',
                              style: const TextStyle(
                                  fontSize: 11.5, color: AppColors.ink4),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: inBin
                              ? AppColors.bgActive
                              : const Color(0x1AD9534F),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          inBin ? '在 bin 里' : '已丢失',
                          style: TextStyle(
                            fontSize: 11,
                            color: inBin ? AppColors.ink2 : const Color(0xFFD9534F),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: () async {
                          await s.envRecord
                              .remove(<String>['${e['name']}'.trim()]);
                          if (mounted) setState(() {});
                        },
                        child: const Text('移除记录',
                            style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                );
              }),
            const SizedBox(height: 14),
            const Text('命令',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink)),
            const SizedBox(height: 6),
            ...tools.map((core.ToolStatus t) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text('${t.label}  ${t.name}',
                                style: const TextStyle(
                                    fontSize: 12.5, color: AppColors.ink)),
                            if (!t.ok && t.alternative.isNotEmpty)
                              Text('替代：${t.alternative}',
                                  style: const TextStyle(
                                      fontSize: 11.5,
                                      color: AppColors.ink4)),
                            if (!t.ok && s.envStaticPlan(t.name) != null)
                              GestureDetector(
                                onTap: () async {
                                  final Map<String, dynamic>? p =
                                      s.envStaticPlan(t.name);
                                  if (p == null) return;
                                  await Clipboard.setData(ClipboardData(
                                      text:
                                          '把 ${t.name} 用静态二进制装进 bin 目录，'
                                          '不要用包管理器，装完 env.record 登记：\n'
                                          '${p['command']}'));
                                  if (mounted) {
                                    ScaffoldMessenger.of(context)
                                        .showSnackBar(const SnackBar(
                                      content: Text('安装命令已复制，粘到对话里发出去即可'),
                                      duration: Duration(seconds: 2),
                                    ));
                                  }
                                },
                                child: const Padding(
                                  padding: EdgeInsets.only(top: 2),
                                  child: Text('不用 root：复制静态安装命令',
                                      style: TextStyle(
                                          fontSize: 11.5,
                                          color: Color(0xFF2F6FEB))),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        t.ok ? (t.version.isEmpty ? '可用' : t.version) : '缺失',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: t.ok ? AppColors.ink3 : const Color(0xFFD9534F),
                        ),
                      ),
                    ],
                  ),
                )),
          ],
        );
      },
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
                width: 96,
                child: Text(k,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.ink3))),
            Expanded(
                child: Text(v,
                    style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.ink,
                        fontFamily: 'monospace'))),
          ],
        ),
      );

  /// 多 Agent：经理值守参数。与网页端「设置 → 多 Agent」同一套字段。
  Widget _supervisorTab() {
    final AppState s = widget.state;
    final core.SupervisorConfig cfg = s.supervisorConfig;
    Widget num(String label, String hint, int value,
        ValueChanged<int> onSet, {int min = 1, int max = 50}) {
      final TextEditingController c =
          TextEditingController(text: '$value');
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 150,
              child: Text(label,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.ink)),
            ),
            SizedBox(
              width: 76,
              child: TextField(
                controller: c,
                style: const TextStyle(fontSize: 12.5),
                decoration: const InputDecoration(isDense: true),
                onSubmitted: (String v) {
                  final int? n = int.tryParse(v);
                  if (n != null) onSet(n.clamp(min, max));
                },
                onEditingComplete: () {
                  final int? n = int.tryParse(c.text);
                  if (n != null) onSet(n.clamp(min, max));
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(hint,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.ink4)),
            ),
          ],
        ),
      );
    }

    return _scroll(<Widget>[
      const _Label('经理值守'),
      const Text(
        '主控像产品经理：把活派给多个子 Agent 并行干，自己值班；子任务有动静会把它叫醒检查，'
        '它也可以按自己的节奏巡检，或给自己补活。下面这些上限只是不让它无限加活。',
        style: TextStyle(fontSize: 12.5, color: AppColors.ink3, height: 1.7),
      ),
      const SizedBox(height: 12),
      const Text('值守模式', style: TextStyle(fontSize: 12.5, color: AppColors.ink)),
      const SizedBox(height: 8),
      SegmentedButton<String>(
        segments: const <ButtonSegment<String>>[
          ButtonSegment<String>(value: 'auto', label: Text('自动')),
          ButtonSegment<String>(value: 'on', label: Text('每次都值守')),
          ButtonSegment<String>(value: 'off', label: Text('不值守')),
        ],
        selected: <String>{cfg.mode},
        showSelectedIcon: false,
        onSelectionChanged: (Set<String> v) => s.setSupervisorConfig(
            cfg.copyWith(mode: v.first, enabled: v.first != 'off')),
      ),
      const SizedBox(height: 6),
      const Text(
        '自动＝主控看这次需求自己决定要不要盯着。你在需求里说“直到完成”“盯着做完”'
        '“别停”，或“不用巡检”“直接给结果”，会直接盖过这里的设置。',
        style: TextStyle(fontSize: 11.5, color: AppColors.ink4, height: 1.7),
      ),
      const SizedBox(height: 10),
      num('并发数', '同时跑几个子 Agent（默认 5）', cfg.concurrency,
          (int v) => s.setSupervisorConfig(cfg.copyWith(concurrency: v)),
          min: 1, max: 16),
      num('巡检次数上限', '经理最多主动检查几次（默认 3）', cfg.maxReviews,
          (int v) => s.setSupervisorConfig(cfg.copyWith(maxReviews: v)),
          min: 0, max: 50),
      num('自己加活上限', '发现漏步骤时最多补派几个任务（默认 3）',
          cfg.maxSelfAssign,
          (int v) => s.setSupervisorConfig(cfg.copyWith(maxSelfAssign: v)),
          min: 0, max: 50),
      num('新开 Agent 上限', '运行中最多再派生几个子 Agent（默认 3）',
          cfg.maxSpawnAgents,
          (int v) => s.setSupervisorConfig(cfg.copyWith(maxSpawnAgents: v)),
          min: 0, max: 50),
      num('派生层级', '子 Agent 能不能再开孙 Agent：1=只能一层（默认 3）',
          cfg.maxDepth,
          (int v) => s.setSupervisorConfig(cfg.copyWith(maxDepth: v)),
          min: 1, max: 8),
      num('打回重做上限', '产出不达标时最多打回几次（默认 3）', cfg.maxRedo,
          (int v) => s.setSupervisorConfig(cfg.copyWith(maxRedo: v)),
          min: 0, max: 20),
      num('空闲巡检间隔（秒）', '没有事件时多久巡检一次；经理自己也会调整（默认 45）',
          cfg.idleReviewSeconds,
          (int v) => s.setSupervisorConfig(cfg.copyWith(idleReviewSeconds: v)),
          min: 5, max: 3600),
      const SizedBox(height: 6),
      const Text('改完立即生效：下一次任务按新参数跑（正在跑的任务不受影响）。',
          style: TextStyle(fontSize: 11.5, color: AppColors.ink4)),
    ]);
  }

  Widget _mcpTab() {
    final AppState s = widget.state;
    final List<McpServerStatus> servers = s.mcpServers;
    final int toolCount =
        servers.fold<int>(0, (int n, McpServerStatus x) => n + x.tools.length);
    return _scroll(<Widget>[
      const _Label('MCP 服务器'),
      const Text(
        '通过 stdio 连接标准 MCP server（filesystem / sqlite / playwright 等），'
        '工具以 mcp.<server>.<tool> 名字注入模型。配置文件位于数据目录的 mcp.json。',
        style: TextStyle(fontSize: 12.5, color: AppColors.ink3, height: 1.7),
      ),
      const SizedBox(height: 10),
      Row(
        children: <Widget>[
          Text('${servers.length} 个 server · $toolCount 个工具',
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink2)),
          const Spacer(),
          _miniButton('重载', () async {
            await s.reloadMcp();
            if (!mounted) return;
            setState(() {});
          }),
        ],
      ),
      const SizedBox(height: 10),
      if (servers.isEmpty)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.sidebar,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text('还没有配置 MCP server。在数据目录新建 mcp.json 后点「重载」。',
              style: TextStyle(fontSize: 12.5, color: AppColors.ink3)),
        )
      else
        ...servers.map((McpServerStatus st) {
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.line, width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(st.config.name,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink)),
                    const SizedBox(width: 8),
                    Text(st.ok ? 'connected' : 'failed',
                        style: TextStyle(
                            fontSize: 11.5,
                            color: st.ok ? AppColors.ok : AppColors.err)),
                    const Spacer(),
                    Text('${st.tools.length} 工具',
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.ink3)),
                  ],
                ),
                const SizedBox(height: 4),
                Text('${st.config.command} ${st.config.args.join(' ')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: AppColors.ink3)),
                if (st.error != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(st.error!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, color: AppColors.err)),
                ],
                if (st.tools.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: st.tools
                        .map((McpToolInfo t) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.bgHover,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(t.name,
                                  style: const TextStyle(
                                      fontSize: 11, color: AppColors.ink2)),
                            ))
                        .toList(),
                  ),
                ],
              ],
            ),
          );
        }),
    ]);
  }

  bool _skillsRequested = false;

  Widget _skillsTab() {
    final AppState s = widget.state;
    if (!_skillsRequested) {
      _skillsRequested = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => s.loadSkills());
    }
    final List<Map<String, dynamic>> list = s.skills;
    return _scroll(<Widget>[
      const _Label('技能'),
      Text(
        '技能是写给 Agent 的工作手册：任务命中时正文会进系统提示词，让它按你的流程办事。'
        '存在项目的 .forgeai/skills/<id>/SKILL.md，可提交进 git 全队共享。',
        style: const TextStyle(
            fontSize: 12.5, color: AppColors.ink3, height: 1.7),
      ),
      const SizedBox(height: 8),
      Text(s.skillsDir.isEmpty ? '（未连接服务端）' : s.skillsDir,
          style: const TextStyle(
              fontSize: 11.5, color: AppColors.ink4, height: 1.6)),
      const SizedBox(height: 10),
      Row(
        children: <Widget>[
          Text('${list.length} 个技能',
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink2)),
          const Spacer(),
          _miniButton('刷新', () => s.loadSkills()),
          const SizedBox(width: 8),
          if (s.isRemote)
            _miniButton('新建技能', () => _openSkillEditor())
          else
            const Text('连接服务端后可在这里管理技能',
                style: TextStyle(fontSize: 11.5, color: AppColors.ink4)),
        ],
      ),
      const SizedBox(height: 6),
      if (list.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 18),
          child: Text('还没有技能。新建一个，或把别人的 SKILL.md 目录丢进上面的目录。',
              style: TextStyle(fontSize: 12, color: AppColors.ink4)),
        )
      else
        ...list.map((Map<String, dynamic> sk) {
          final bool on = sk['enabled'] != false;
          return Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.line, width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        (sk['name'] ?? '').toString(),
                        style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.ink,
                            fontWeight: FontWeight.w600),
                      ),
                    ),
                    _miniButton('编辑', () => _openSkillEditor(skill: sk)),
                    const SizedBox(width: 6),
                    _miniButton('删除', () => _confirmDeleteSkill(sk)),
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 22,
                      child: FittedBox(
                        child: Switch(
                          value: on,
                          onChanged: s.isRemote
                              ? (bool v) => s.toggleSkill(
                                  (sk['id'] ?? '').toString(), v)
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  (sk['description'] ?? '').toString().isEmpty
                      ? '（无描述，建议补一句，否则模型不知道什么时候用它）'
                      : (sk['description'] ?? '').toString(),
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.ink3, height: 1.6),
                ),
                const SizedBox(height: 4),
                Text(
                  '${sk['id']} · ${sk['chars'] ?? 0} 字',
                  style: const TextStyle(
                      fontSize: 11, color: AppColors.ink4, height: 1.5),
                ),
              ],
            ),
          );
        }),
    ]);
  }

  Future<void> _openSkillEditor({Map<String, dynamic>? skill}) async {
    final AppState s = widget.state;
    final Map<String, String>? r = await showDialog<Map<String, String>>(
      context: context,
      builder: (BuildContext ctx) => _SkillEditorDialog(skill: skill),
    );
    if (r == null || !mounted) return;
    final String? err = await s.saveSkill(
      id: skill?['id']?.toString(),
      name: r['name'] ?? '',
      description: r['description'] ?? '',
      content: r['content'] ?? '',
      enabled: skill?['enabled'] != false,
    );
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(err ?? '已保存 ${r['name']}')));
  }

  Future<void> _confirmDeleteSkill(Map<String, dynamic> skill) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('删除技能'),
        content: Text('确定删除「${skill['name']}」？目录会一并删掉。'),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await widget.state.deleteSkill((skill['id'] ?? '').toString());
    if (mounted) setState(() {});
  }

  Widget _miniButton(String label, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      hoverColor: AppColors.bgHover,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: AppColors.line, width: 0.8),
        ),
        child: Text(label,
            style: const TextStyle(fontSize: 12, color: AppColors.ink2)),
      ),
    );
  }

  Widget _scroll(List<Widget> children) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _generalTab() {
    final AppState s = widget.state;
    return _scroll(<Widget>[
      const _Label('连接模式'),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: s.isRemote ? AppColors.okSoft : AppColors.bgSubtle,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.line),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              s.isRemote ? Icons.cloud_done_outlined : Icons.computer_rounded,
              size: 15,
              color: s.isRemote ? AppColors.ok : AppColors.ink3,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                s.isRemote
                    ? '远程模式 · ${s.remoteUrl}（共享远端工作区）'
                    : '本地模式 · 工作区 ~/ForgeAI/workspace',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: AppColors.ink2),
              ),
            ),
            if (s.isRemote)
              TextButton(
                onPressed: _connecting ? null : _disconnect,
                child: const Text('断开'),
              ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      Row(
        children: <Widget>[
          Expanded(
            flex: 3,
            child: TextField(
              controller: _remoteUrl,
              decoration: const InputDecoration(
                labelText: '远端服务地址',
                hintText: 'http://192.168.1.10:8787',
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: TextField(
              controller: _remoteToken,
              obscureText: true,
              decoration: const InputDecoration(labelText: '访问 Token'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        children: <Widget>[
          OutlinedButton(
            onPressed: _connecting ? null : _connect,
            child: Text(_connecting ? '连接中…' : '连接远程服务'),
          ),
          const SizedBox(width: 10),
          if (_connMsg.isNotEmpty)
            Expanded(
              child: Text(
                _connMsg,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: _connError ? AppColors.err : AppColors.ok,
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 6),
      const Text(
        '连接后桌面端会把文件、模型、Agent 分配与需求执行转发到远端无头服务，Token 加密保存在本机。',
        style: TextStyle(fontSize: 11.5, color: AppColors.ink4),
      ),
      const SizedBox(height: 18),
      const _Label('Linux 无头网页服务'),
      const Text(
        '桌面端与无头服务共享核心库；无头模式通过 headless/bin/serve.dart 启动。',
        style: TextStyle(fontSize: 12, color: AppColors.ink3),
      ),
      const SizedBox(height: 8),
      Row(
        children: <Widget>[
          Expanded(
            child: TextField(
              controller: _host,
              decoration: const InputDecoration(labelText: '监听地址'),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 100,
            child: TextField(
              controller: _port,
              decoration: const InputDecoration(labelText: '端口'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: <Widget>[
          OutlinedButton(
            onPressed: () {
              s.headlessConfig.host = _host.text.trim();
              s.headlessConfig.port = int.tryParse(_port.text.trim()) ?? 8787;
              setState(() => _msg = '已更新配置：${s.headlessConfig.accessUrl}');
            },
            child: const Text('保存无头配置'),
          ),
          const SizedBox(width: 10),
          if (_msg.isNotEmpty)
            Expanded(
              child: Text(
                _msg,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: AppColors.ok),
              ),
            ),
        ],
      ),
      const SizedBox(height: 18),
      const _Label('安全与存储'),
      const Text(
        '· API Key 以 ChaCha20-Poly1305 认证加密后保存在 ~/ForgeAI/data，文件权限 600\n'
        '· 机器种子随机生成（machine.seed），可用 FORGEAI_MACHINE_SEED 覆盖\n'
        '· 模型配置只保存 apiKeyRef，不写任何明文密钥\n'
        '· 工具写入/修改文件前自动生成版本快照，可撤销',
        style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.7),
      ),
    ]);
  }

  Widget _updateTab() {
    return _scroll(<Widget>[
      const _Label('版本与更新'),
      Row(
        children: <Widget>[
          Text(
            '当前版本 v${UpdateService.currentVersion}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink2),
          ),
          const Spacer(),
          OutlinedButton(
            onPressed: _updBusy ? null : _checkUpdate,
            child: const Text('检查更新'),
          ),
          if (_hasUpdate && _latestTag != null) ...<Widget>[
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _updBusy ? null : _downloadUpdate,
              child: const Text('下载并更新'),
            ),
          ],
        ],
      ),
      if (_updMsg.isNotEmpty) ...<Widget>[
        const SizedBox(height: 10),
        Text(
          _updMsg,
          style: const TextStyle(fontSize: 12, color: AppColors.ink3),
        ),
      ],
      const SizedBox(height: 8),
      const Text(
        '更新只替换程序目录，工作区与配置保存在 ~/ForgeAI，不会丢失。',
        style: TextStyle(fontSize: 11.5, color: AppColors.ink4),
      ),
      const SizedBox(height: 18),
      const _Label('上下文与压缩'),
      Builder(builder: (BuildContext _) {
        final core.ModelConfig? cfg = widget.state.models.get('default');
        if (cfg == null) {
          return const Text(
            '尚未配置模型。配置模型后会自动识别常见模型最长上下文，并在「模型」页设置 70%~80% 自动压缩阈值。',
            style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
          );
        }
        return Text(
          '当前模型 ${cfg.modelId}：最长上下文约 ${core.ModelContextCatalog.formatTokens(cfg.effectiveContextWindow)}'
          '（${cfg.contextWindowAuto ? '自动识别${cfg.contextSourceLabel != null ? ' · ${cfg.contextSourceLabel}' : ' · 兜底'} ' : '手动设置'}）\n'
          '达到 ${(cfg.contextCompressRatio * 100).round()}%（约 ${core.ModelContextCatalog.formatTokens(cfg.compressAtTokens)} tokens）时自动压缩较早上下文为摘要；可在「模型」页调整。',
          style:
              const TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
        );
      }),
    ]);
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: AppColors.ink2,
        ),
      ),
    );
  }
}


/// 技能编辑弹层：名称 / 描述 / 正文。
class _SkillEditorDialog extends StatefulWidget {
  final Map<String, dynamic>? skill;
  const _SkillEditorDialog({this.skill});

  @override
  State<_SkillEditorDialog> createState() => _SkillEditorDialogState();
}

class _SkillEditorDialogState extends State<_SkillEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _desc;
  late final TextEditingController _body;

  static const String _template = '## 什么时候用\n'
      '（一句话说明触发场景，Agent 会拿它跟任务比对）\n\n'
      '## 步骤\n1. 先确认……\n2. 再执行……\n3. 最后自检……\n\n'
      '## 硬性要求\n- 不要……\n- 必须……';

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
        text: (widget.skill?['name'] ?? '').toString());
    _desc = TextEditingController(
        text: (widget.skill?['description'] ?? '').toString());
    _body = TextEditingController(
        text: (widget.skill?['content'] ?? '').toString().isEmpty
            ? _template
            : (widget.skill?['content'] ?? '').toString());
  }

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool editing = widget.skill != null;
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(editing ? '编辑技能' : '新建技能',
          style: const TextStyle(fontSize: 16, color: AppColors.ink)),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text('名称',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              const SizedBox(height: 4),
              TextField(
                controller: _name,
                decoration: const InputDecoration(hintText: '例如：提交规范'),
              ),
              const SizedBox(height: 10),
              const Text('描述（模型据此判断什么时候用）',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              const SizedBox(height: 4),
              TextField(
                controller: _desc,
                decoration: const InputDecoration(
                    hintText: '例如：生成符合 Conventional Commits 的提交信息'),
              ),
              const SizedBox(height: 10),
              const Text('正文（Markdown，写给 Agent 看）',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              const SizedBox(height: 4),
              TextField(
                controller: _body,
                minLines: 10,
                maxLines: 16,
                style: const TextStyle(fontSize: 12.5, height: 1.6),
                decoration: const InputDecoration(
                    hintText: '步骤、硬性要求、示例……'),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.ink),
          onPressed: () {
            final String name = _name.text.trim();
            if (name.isEmpty) return;
            Navigator.pop(context, <String, String>{
              'name': name,
              'description': _desc.text.trim(),
              'content': _body.text,
            });
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
