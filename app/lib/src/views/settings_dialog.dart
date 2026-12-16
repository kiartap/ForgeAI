import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:forgeai_core/forgeai_core.dart' as core;
import '../state/app_state.dart';
import '../state/update_service.dart';
import '../theme.dart';

/// 设置弹窗：连接模式（本地 / 远程无头服务）、版本检查与一键更新、
/// Linux 无头配置、数据与安全说明。
class SettingsDialog extends StatefulWidget {
  final AppState state;
  const SettingsDialog({super.key, required this.state});

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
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

  @override
  void initState() {
    super.initState();
    _host = TextEditingController(text: widget.state.headlessConfig.host);
    _port = TextEditingController(text: '${widget.state.headlessConfig.port}');
    _remoteUrl = TextEditingController(text: widget.state.remoteUrl);
  }

  @override
  void dispose() {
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
        _connMsg = '连接失败：${e.toString().replaceFirst(RegExp(r'^\w*Exception:?\s*'), '')}';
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
        _updMsg = newer
            ? '发现新版本 $tag'
            : '已是最新版本（$tag）';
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
      final stage = await UpdateService.downloadAndStage(tag, onProgress: (int got, int total) {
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
      // 让独立更新脚本接管：当前进程退出后替换程序目录并重新启动。
      await Future<void>.delayed(const Duration(milliseconds: 700));
      exit(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _updBusy = false;
        _updMsg = '更新失败：${e.toString().replaceFirst(RegExp(r'^\w*Exception:?\s*'), '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppState s = widget.state;
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('设置',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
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
                const SizedBox(height: 8),
                Text(
                  _updMsg,
                  style: const TextStyle(fontSize: 12, color: AppColors.ink3),
                ),
              ],
              const SizedBox(height: 4),
              const Text(
                '更新只替换程序目录，工作区与配置保存在 ~/ForgeAI，不会丢失。',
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
                        style: const TextStyle(
                            fontSize: 11.5, color: AppColors.ok),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),

              const _Label('上下文与压缩'),
              Builder(builder: (BuildContext _) {
                final core.ModelConfig? cfg = s.models.get('default');
                if (cfg == null) {
                  return const Text(
                    '尚未配置模型。配置模型后会自动识别常见模型最长上下文，并在「模型」面板设置 70%~80% 自动压缩阈值。',
                    style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
                  );
                }
                return Text(
                  '当前模型 ${cfg.modelId}：最长上下文约 ${core.ModelContextCatalog.formatTokens(cfg.effectiveContextWindow)}'
                  '（${cfg.contextWindowAuto ? '自动识别${cfg.contextSourceLabel != null ? ' · ${cfg.contextSourceLabel}' : ' · 兜底'} ' : '手动设置'}）\n'
                  '达到 ${(cfg.contextCompressRatio * 100).round()}%（约 ${core.ModelContextCatalog.formatTokens(cfg.compressAtTokens)} tokens）时自动压缩较早上下文为摘要；可在「模型」面板调整。',
                  style: const TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.6),
                );
              }),
              const SizedBox(height: 18),

              const _Label('安全与存储'),
              const Text(
                '· API Key 以 ChaCha20-Poly1305 认证加密后保存在 ~/ForgeAI/data，文件权限 600\n'
                '· 机器种子随机生成（machine.seed），可用 FORGEAI_MACHINE_SEED 覆盖\n'
                '· 模型配置只保存 apiKeyRef，不写任何明文密钥\n'
                '· 工具写入/修改文件前自动生成版本快照，可撤销',
                style: TextStyle(fontSize: 12, color: AppColors.ink3, height: 1.7),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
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
