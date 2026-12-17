/// Agent 的自我配置工具：让它能给自己补工具、加技能、接 MCP。
///
/// 设计原则：
/// - 只暴露「可逆、可审计」的动作，写入都落在项目或数据目录里（能 git diff / 能删）；
/// - 权限沿用宿主的 PermissionPolicy：读类要 read，写类要 write，装包要 terminal；
/// - 返回结构统一带上"下一步该做什么"，模型不用猜。
library;

import 'dart:io';

import '../plugins/agent_tool_registry.dart';
import '../plugins/mcp_client.dart';
import '../plugins/mcp_config.dart';
import '../project/skill_registry.dart';
import '../runtime/cancellation.dart';
import '../security/permission_policy.dart';
import '../terminal/env_record.dart';
import '../terminal/toolchain.dart';

void registerSelfConfigTools(
  AgentToolRegistry registry, {
  required PermissionPolicy? policy,
  SkillRegistry? Function()? skills,
  McpManager? mcp,
  McpConfigStore? mcpStore,
  Future<void> Function()? reloadMcp,
  String? dataDir,
}) {
  void require(Permission p) {
    if (policy != null && !policy.has(p)) {
      throw StateError('permission_denied: ${p.wireName}');
    }
  }

  SkillRegistry? reg() {
    try {
      return skills?.call();
    } catch (_) {
      return null;
    }
  }

  // ── 环境：看有什么、缺什么、自己装 ─────────────────────────────

  registry.registerLocal(
    name: 'env.list',
    description: '查看当前执行环境里有哪些命令（git/python3/unzip/node…）。'
        '开工前不确定某个命令在不在时先调这个，别靠试错。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'only_missing': <String, dynamic>{
          'type': 'boolean',
          'description': '只返回缺失的命令，默认 false',
        },
      },
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final List<ToolStatus> all =
          await Toolchain.active.probe(withVersion: true);
      final bool onlyMissing = args['only_missing'] == true;
      final List<ToolStatus> list =
          onlyMissing ? all.where((ToolStatus t) => !t.ok).toList() : all;
      final String binDir = Toolchain.active.binDir;
      // 环境记录：这台机器上以前给自己补过什么，换会话也不用重新试错。
      final List<Map<String, dynamic>> installed =
          EnvRecord(dataDir ?? '').toJsonList(binDir: binDir);
      return <String, dynamic>{
        'tools': list.map((ToolStatus t) => t.toJson()).toList(growable: false),
        'missing': all
            .where((ToolStatus t) => !t.ok)
            .map((ToolStatus t) => t.name)
            .toList(growable: false),
        'package_manager': Toolchain.active.packageManager,
        'bin_dir': binDir,
        'installed': installed,
        'hint': all.any((ToolStatus t) => !t.ok)
            ? (binDir.isEmpty
                ? '缺命令用 env.install 装（或让用户在设置里指定数据目录，'
                    '好把静态二进制放进 <数据目录>/bin）'
                : '缺命令用 env.install 装；装不上就把静态二进制下载到 $binDir，'
                    'chmod +x 后立刻可用，再用 env.record 登记')
            : '工具齐全，直接干活',
      };
    },
  );

  registry.registerLocal(
    name: 'env.install',
    description: '用系统包管理器安装缺失的命令（如 unzip / python3 / node / ripgrep）。'
        '装不了时会返回原因，此时改用替代命令，不要反复重试。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'tools': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
          'description': '命令名或包名列表，例如 ["unzip","jq"]',
        },
      },
      'required': <String>['tools'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.terminal);
      final Object? raw = args['tools'];
      final List<String> names = (raw is List)
          ? raw.map((Object? e) => e.toString().trim()).where((String e) => e.isNotEmpty).toList()
          : <String>[];
      if (names.isEmpty) {
        return <String, dynamic>{'ok': false, 'message': 'tools 不能为空'};
      }
      final Map<String, dynamic> r = await Toolchain.active.install(names);
      final List<ToolStatus> after =
          await Toolchain.active.probe(withVersion: false);
      final List<String> availableNow = after
          .where((ToolStatus t) => t.ok)
          .map((ToolStatus t) => t.name)
          .toList(growable: false);
      r['available_now'] = availableNow;
      // 装成了就自动记账，换会话也知道这机器上有什么。
      if (r['ok'] == true && dataDir != null && dataDir.isNotEmpty) {
        final List<EnvRecordEntry> registered = <EnvRecordEntry>[
          for (final String n in availableNow)
            if (names.any((String want) => want == n))
              EnvRecordEntry(
                name: n,
                command: 'env.install ${names.join(' ')}',
                source: 'env.install（${Toolchain.active.packageManager}）',
              ),
        ];
        if (registered.isNotEmpty) {
          await EnvRecord(dataDir).add(registered);
        }
      }
      return r;
    },
  );

  registry.registerLocal(
    name: 'env.record',
    description: '把你自己补进环境的命令登记到环境记录里（<数据目录>/env.json）。'
        '手动下载静态二进制、解压到 bin 目录之后必须调一次：'
        '下次换会话 env.list 会直接带出"这台机器上装过什么、怎么装的"，不用重装。'
        'env.install 装成的会自动记账，不用重复调。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'tools': <String, dynamic>{
          'type': 'array',
          'description': '命令名列表，或带细节的对象列表',
          'items': <String, dynamic>{
            'anyOf': <dynamic>[
              <String, dynamic>{'type': 'string'},
              <String, dynamic>{
                'type': 'object',
                'properties': <String, dynamic>{
                  'name': <String, dynamic>{'type': 'string'},
                  'command': <String, dynamic>{'type': 'string'},
                  'source': <String, dynamic>{'type': 'string'},
                  'note': <String, dynamic>{'type': 'string'},
                },
                'required': <String>['name'],
              },
            ],
          },
        },
      },
      'required': <String>['tools'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      if (dataDir == null || dataDir.isEmpty) {
        return <String, dynamic>{
          'ok': false,
          'message': '没有数据目录，无法记账。请让用户在设置里指定数据目录。',
        };
      }
      final Object? raw = args['tools'];
      final List<EnvRecordEntry> entries = <EnvRecordEntry>[];
      if (raw is List) {
        for (final Object? item in raw) {
          if (item is String) {
            final String n = item.trim();
            if (n.isNotEmpty) entries.add(EnvRecordEntry(name: n));
          } else if (item is Map) {
            final EnvRecordEntry e =
                EnvRecordEntry.fromJson(item.cast<String, dynamic>());
            if (e.name.isNotEmpty) entries.add(e);
          }
        }
      }
      if (entries.isEmpty) {
        return <String, dynamic>{'ok': false, 'message': 'tools 不能为空'};
      }
      final EnvRecord record = EnvRecord(dataDir);
      final List<EnvRecordEntry> all = await record.add(entries);
      final String binDir = Toolchain.active.binDir;
      return <String, dynamic>{
        'ok': true,
        'recorded': entries.map((EnvRecordEntry e) => e.name).toList(),
        'total': all.length,
        'file': '${dataDir.replaceAll(r'\', '/')}/env.json',
        'installed': record.toJsonList(binDir: binDir),
        'hint': binDir.isEmpty
            ? '记录已存，但当前没有 bin 目录，PATH 里找不到这些命令'
            : '记录已存；下次 env.list 会带出这条',
      };
    },
  );

  // ── 技能：读、写（等于给自己加工作手册） ───────────────────────

  registry.registerLocal(
    name: 'skill.list',
    description: '列出项目里已安装的技能（.forgeai/skills）。任务沾边时先看有没有现成流程。',
    inputSchema: <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}},
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final SkillRegistry? r = reg();
      if (r == null) return <String, dynamic>{'skills': const <dynamic>[], 'message': '没有打开项目'};
      return <String, dynamic>{
        'dir': r.dir,
        'skills': r.scan().map((Skill s) => s.toJson()).toList(growable: false),
      };
    },
  );

  registry.registerLocal(
    name: 'skill.read',
    description: '读取某个技能的完整正文（SKILL.md 内容）。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{'type': 'string', 'description': '技能 id（目录名）'},
      },
      'required': <String>['id'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final SkillRegistry? r = reg();
      final String id = (args['id'] ?? '').toString().trim();
      final Skill? s = r?.read(id);
      if (s == null) return <String, dynamic>{'ok': false, 'message': '没有技能 $id'};
      return <String, dynamic>{
        'ok': true,
        'id': s.id,
        'name': s.name,
        'description': s.description,
        'content': s.content,
      };
    },
  );

  registry.registerLocal(
    name: 'skill.save',
    description: '把这次踩到的坑 / 固定流程写成技能，下次（包括别的子 Agent）会自动看到。'
        'name 必填，description 要写清"什么时候用它"，content 用 Markdown 写步骤与硬性要求。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{
          'type': 'string',
          'description': '留空表示新建；填已有 id 表示更新',
        },
        'name': <String, dynamic>{'type': 'string', 'description': '技能名称'},
        'description': <String, dynamic>{
          'type': 'string',
          'description': '一句话说明触发场景',
        },
        'content': <String, dynamic>{'type': 'string', 'description': '正文（Markdown）'},
      },
      'required': <String>['name', 'content'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final SkillRegistry? r = reg();
      if (r == null) return <String, dynamic>{'ok': false, 'message': '没有打开项目'};
      try {
        final Skill s = await r.save(
          id: (args['id'] ?? '').toString(),
          name: (args['name'] ?? '').toString(),
          description: (args['description'] ?? '').toString(),
          content: (args['content'] ?? '').toString(),
        );
        return <String, dynamic>{
          'ok': true,
          'id': s.id,
          'path': s.path,
          'message': '已保存技能 ${s.name}，后续任务会自动注入',
        };
      } on ArgumentError catch (e) {
        return <String, dynamic>{'ok': false, 'message': e.message};
      }
    },
  );

  // ── MCP：给自己接工具 ─────────────────────────────────────────

  registry.registerLocal(
    name: 'mcp.list',
    description: '查看已配置的 MCP server 与它们提供的工具。',
    inputSchema: <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}},
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final List<Map<String, dynamic>> servers =
          (mcp?.toJsonList() ?? const <Map<String, dynamic>>[]);
      if (servers.isEmpty) {
        final List<McpServerConfig> cfgs = mcpStore?.load() ?? const <McpServerConfig>[];
        return <String, dynamic>{
          'servers': cfgs.map((McpServerConfig c) => c.toJson()).toList(growable: false),
          'connected': false,
          'message': cfgs.isEmpty ? '还没有配置 MCP server，可用 mcp.add 添加' : '已配置但未连接',
        };
      }
      return <String, dynamic>{'servers': servers, 'connected': true};
    },
  );

  registry.registerLocal(
    name: 'mcp.add',
    description: '给当前项目接一个 stdio MCP server（相当于给自己加一组工具）。'
        'name 用短英文，command 是启动命令，args 是参数数组。保存后会立即尝试连接。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'name': <String, dynamic>{'type': 'string'},
        'command': <String, dynamic>{'type': 'string'},
        'args': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
        },
        'env': <String, dynamic>{'type': 'object'},
      },
      'required': <String>['name', 'command'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final McpConfigStore? store = mcpStore;
      if (store == null) {
        return <String, dynamic>{
          'ok': false,
          'message': '服务端没有启用数据目录（--data-dir），MCP 配置无处保存',
        };
      }
      final McpServerConfig? cfg = McpServerConfig.fromJson(args);
      if (cfg == null) {
        return <String, dynamic>{'ok': false, 'message': 'name 与 command 必填'};
      }
      final List<McpServerConfig> configs = List<McpServerConfig>.of(store.load());
      configs.removeWhere((McpServerConfig c) => c.name == cfg.name);
      configs.add(cfg);
      await store.save(configs);
      if (reloadMcp != null) {
        try {
          await reloadMcp();
        } catch (e) {
          return <String, dynamic>{
            'ok': true,
            'message': '已保存 ${cfg.name}，但重连失败：$e（下次重载会再试）',
          };
        }
      }
      final McpServerStatus? st =
          mcp?.servers.where((McpServerStatus s) => s.config.name == cfg.name).firstOrNull;
      return <String, dynamic>{
        'ok': true,
        'name': cfg.name,
        'connected': st?.ok ?? false,
        'tools': st?.tools.map((McpToolInfo t) => t.name).toList(growable: false) ??
            const <String>[],
        'error': st?.error,
        'message': (st?.ok ?? false)
            ? '已连接 ${cfg.name}，工具名为 mcp.${cfg.name}.<tool>'
            : '已写入配置，连接未成功，可用 mcp.list 看错误',
      };
    },
  );

  registry.registerLocal(
    name: 'mcp.remove',
    description: '移除一个已配置的 MCP server 并断开连接。',
    inputSchema: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'name': <String, dynamic>{'type': 'string'},
      },
      'required': <String>['name'],
    },
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.write);
      final McpConfigStore? store = mcpStore;
      if (store == null) return <String, dynamic>{'ok': false, 'message': '未启用数据目录'};
      final String name = (args['name'] ?? '').toString().trim();
      final List<McpServerConfig> configs = List<McpServerConfig>.of(store.load());
      final int before = configs.length;
      configs.removeWhere((McpServerConfig c) => c.name == name);
      if (configs.length == before) {
        return <String, dynamic>{'ok': false, 'message': '没有 $name'};
      }
      await store.save(configs);
      if (reloadMcp != null) {
        try {
          await reloadMcp();
        } catch (_) {}
      }
      return <String, dynamic>{'ok': true, 'message': '已移除 $name'};
    },
  );

  // ── 只读的自检：让 Agent 知道自己跑在什么配置上 ─────────────────

  registry.registerLocal(
    name: 'self.status',
    description: '查看自己的运行配置：项目根、数据目录、可用工具数、技能数、MCP 数、PATH。'
        '排查"为什么我干不了某件事"时先看这个。',
    inputSchema: <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}},
    handler: (Map<String, dynamic> args, {CancelToken? cancel}) async {
      require(Permission.read);
      final SkillRegistry? r = reg();
      final List<Skill> sk = r?.scan() ?? const <Skill>[];
      return <String, dynamic>{
        'data_dir': dataDir ?? '（未启用）',
        'bin_dir': Toolchain.active.binDir,
        'extra_paths': Toolchain.active.extraPaths,
        'path_entries': Toolchain.active.pathValue
            .split(Platform.isWindows ? ';' : ':')
            .where((String p) => p.isNotEmpty)
            .take(12)
            .toList(growable: false),
        'skills': sk.length,
        'skills_enabled': sk.where((Skill s) => s.enabled).length,
        'skills_dir': r?.dir,
        'mcp_servers': mcp?.servers.length ?? 0,
        'tools_registered': registry.all.length,
      };
    },
  );
}

/// 给系统提示词用的"你能给自己加东西"说明。放在角色提示词末尾，
/// 避免模型遇到能力缺口就摆手说做不到。
const String selfConfigGuide = '''
自我扩展（遇到能力缺口时先想这里，不要直接说做不到）：
- 缺命令：env.list 看有什么（顺带看 installed：这台机器以前补过什么）→ env.install 装（如 unzip / python3 / jq）→ 装不上就按返回的替代方案换命令，别反复重试同一条。
- 包管理器装不动时（没有 root/sudo、源里没这个包、太大超时）：env.install 会回 static_plans，
  照着 command 在 terminal.run 里执行即可（不需要 root），装完 env.record 登记；
  不要反复重试同一条 apt 命令。
- 自己加环境一律装进 bin_dir（env.list 返回的 <数据目录>/bin），不要往 /usr/local 或别处塞：
  下载静态二进制 → 解压到 bin_dir → chmod +x → 立刻可用（PATH 每次执行现拼，不用重启）。
  装完（env.install 之外的手动安装）必须调 env.record 登记名字和来源，这是这台机器唯一的环境账本；
  没登记的等于下次换会话就得重装一遍。bin_dir 为空时先让用户在设置里指定数据目录。
- 缺流程：skill.list / skill.read 看项目里有没有现成技能；这次摸索出的稳定做法，用 skill.save 写成技能，后续任务和别的 Agent 都会自动带上。
- 缺工具：mcp.list 看已接的 MCP；需要新能力时用 mcp.add 接一个 stdio MCP server（如 filesystem、sqlite、playwright），工具会以 mcp.<name>.<tool> 出现。
- 不确定自己有什么：self.status。
- 这些改动都落在项目 .forgeai/ 或数据目录里，可被用户查看和回滚；不要绕过它们去手改宿主配置。''';
