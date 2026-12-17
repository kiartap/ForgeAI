/// ForgeAI Linux 无头模式入口。
///
/// 运行核心服务、任务系统与带 Token 的网页 UI。
/// Token 由程序生成或用户配置，安全存储，不进命令行参数/URL/普通日志。
import 'dart:io';

import 'package:forgeai_core/forgeai_core.dart';

// Dart 2.17 兼容：不使用无名称 library 指令。

Future<void> main(List<String> args) async {
  final _Options opt = _Options.parse(args);
  if (opt.help) {
    stdout.writeln(_Options.helpText);
    return;
  }

  final Logger logger = Logger();

  // 数据目录：密钥密文、Token、模型配置、随机机器种子。默认放在当前目录。
  final Directory dataDir = Directory(
    opt.dataDir ?? Platform.environment['FORGEAI_DATA_DIR'] ?? 'forgeai_data',
  );
  if (!dataDir.existsSync()) dataDir.createSync(recursive: true);

  // 机器种子：优先 FORGEAI_MACHINE_SEED；未提供时生成随机种子文件（600 权限），
  // 不再使用写死的默认种子。
  final String machineSeed = await loadOrCreateMachineSeed(
    dataDir,
    envSeed: Platform.environment['FORGEAI_MACHINE_SEED'],
  );
  final DiskSecretStore diskSecrets =
      DiskSecretStore(machineSeed: machineSeed, dataDir: dataDir);
  final TokenAuth auth = TokenAuth(secrets: diskSecrets, logger: logger);
  await auth.initialize(userConfiguredToken: opt.token);

  final MessageBus bus = MessageBus();
  final ProjectManager projects = ProjectManager(logger: logger);
  final ModelManager models = ModelManager(
    secrets: SecretStoreRef(diskSecrets),
  );
  // 恢复已保存的模型配置（只含 apiKeyRef，密钥在加密密钥库中）。
  final File modelsFile = File(
      '${dataDir.path}${Platform.pathSeparator}models.json');
  models.loadFromFile(modelsFile);

  final MasterAgent master = MasterAgent(
    id: 'master',
    bus: bus,
    models: models,
    queue: TaskQueue(),
    logger: logger,
    modelConfigId: 'default',
  );

  final ServerConfig config = ServerConfig();
  config.host = opt.host;
  config.port = opt.port;
  config.https = opt.https;
  config.certPath = opt.certPath;
  config.keyPath = opt.keyPath;
  config.reverseProxyHeader = opt.reverseProxyHeader;
  if (opt.lanConfirmed) {
    config.setListenAddress(opt.host, confirmed: true);
  }
  if (opt.https && (opt.certPath == null || opt.keyPath == null)) {
    stderr.writeln('错误：--https 需要同时提供 --cert 与 --key');
    exitCode = 2;
    return;
  }

  final WebServer server = WebServer(
    config: config,
    auth: auth,
    bus: bus,
    projects: projects,
    master: master,
    logger: logger,
    models: models,
    secrets: diskSecrets,
    onModelsChanged: () => models.saveToFile(modelsFile),
    dataDir: dataDir.path,
  );
  final String persistCtxEnv =
      (Platform.environment['FORGEAI_PERSIST_AGENT_CONTEXT'] ?? '1').toLowerCase();
  server.persistAgentContext =
      persistCtxEnv != '0' && persistCtxEnv != 'false';
  // 网页资源目录：未显式指定时，优先使用可执行文件同级的 console.html
  // （便于发布单文件二进制），否则回退到常见仓库路径。
  String? webRoot = opt.webRoot;
  if (webRoot == null) {
    final Directory exeDir = File(Platform.resolvedExecutable).parent;
    if (File('${exeDir.path}${Platform.pathSeparator}console.html').existsSync()) {
      webRoot = exeDir.path;
    }
  }
  server.webRoot = webRoot;

  final File pidFile = File('${dataDir.path}${Platform.pathSeparator}forgeai.pid');

  if (opt.regenToken) {
    final String token = await auth.regenerateToken();
    stdout.writeln('新访问 Token（仅显示一次）: $token');
    return;
  }

  if (opt.stop) {
    if (!pidFile.existsSync()) {
      stdout.writeln('服务未运行（无 pid 文件）');
      return;
    }
    final int? pid = int.tryParse(pidFile.readAsStringSync().trim());
    if (pid != null) {
      try {
        Process.killPid(pid, ProcessSignal.sigterm);
        stdout.writeln('已向进程 $pid 发送停止信号');
      } catch (_) {
        stdout.writeln('进程 $pid 不存在或无法停止');
      }
    }
    try {
      pidFile.deleteSync();
    } catch (_) {}
    return;
  }

  if (opt.status) {
    bool running = false;
    if (pidFile.existsSync()) {
      final int? pid = int.tryParse(pidFile.readAsStringSync().trim());
      if (pid != null) {
        try {
          final ProcessResult r = await Process.run('kill', <String>['-0', '$pid']);
          running = r.exitCode == 0;
        } catch (_) {
          running = false;
        }
      }
    }
    stdout.writeln('访问地址: ${config.accessUrl}');
    stdout.writeln('Token 提示: ${auth.tokenHint}');
    stdout.writeln('状态: ${running ? "运行中" : "未启动"}');
    return;
  }

  // 打开项目（若指定）
  Project? activeProject;
  if (opt.projectRoot != null) {
    activeProject = projects.create(
      id: 'headless-project',
      name: '无头项目',
      rootPath: opt.projectRoot!,
    );
  }

  // 代码工具与内置工具：把模型输出/工具调用真正写入工作区（版本快照可回退）。
  CodeTool? codeTool;
  if (activeProject != null) {
    final PermissionPolicy policy = PermissionPolicy()
      ..grant(Permission.read)
      ..grant(Permission.write)
      ..grant(Permission.terminal);
    final Workspace workspace = Workspace(
      project: activeProject,
      policy: policy,
      logger: logger,
      // 无头服务没有交互弹窗：覆盖已有文件直接放行，写前快照可回滚。
      requestConfirm: (String path, String op, String detail) async {
        logger.info('workspace', 'auto-confirm $op $path');
        return true;
      },
    );
    codeTool = CodeTool(workspace: workspace, logger: logger);
    server.codeTool = codeTool;
    // 与 Web API 共享同一工作区，保证版本历史/diff 一致。
    server.registerWorkspace(activeProject, workspace);
    // 宿主内置工具：所有子 Agent 通过 function calling 真实读写文件、搜索、执行命令。
    registerBuiltinTools(server.toolRegistry, workspace: workspace, policy: policy);
  }

  // 注册默认子 Agent：全部角色都绑定模型（'default'），code/review 额外带代码工具。
  for (final String role in <String>['code', 'review', 'search', 'terminal', 'build', 'test']) {
    final bool coding = role == 'code' || role == 'review';
    master.registerSubAgent(SubAgent(
      id: 'sub-$role',
      role: role,
      description: '负责 $role 任务',
      bus: bus,
      models: models,
      logger: logger,
      modelConfigId: 'default',
      codeTool: coding ? codeTool : null,
      targetPath: coding ? 'generated_output.txt' : null,
    ));
  }
  // 恢复上次持久化的动态子 Agent（定义、继承关系、总结/完整上下文）。
  await server.loadPersistedAgents();

  await server.start();
  pidFile.writeAsStringSync('$pid');
  stdout.writeln('ForgeAI 无头服务已启动');
  stdout.writeln('访问地址: ${config.accessUrl}');
  stdout.writeln('Token 提示: ${auth.tokenHint}（完整 Token 由程序生成并加密保存）');
  stdout.writeln('首次登录请使用 --token 配置或通过 API 获取。');

  // Ctrl+C 优雅停止
  Future<void> shutdown() async {
    stdout.writeln('\n正在停止服务…');
    await server.stop();
    try {
      if (pidFile.existsSync()) pidFile.deleteSync();
    } catch (_) {}
    exit(0);
  }

  ProcessSignal.sigint.watch().listen((_) => shutdown());
  if (!Platform.isWindows) {
    ProcessSignal.sigterm.watch().listen((_) => shutdown());
  }

  // 常驻
  await Future<void>.delayed(Duration(days: 365));
}

class _Options {
  String host = '127.0.0.1';
  int port = 8787;
  String? token;
  String? projectRoot;
  String? webRoot;
  String? dataDir;
  bool help = false;
  bool status = false;
  bool regenToken = false;
  bool lanConfirmed = false;
  bool stop = false;
  bool https = false;
  String? certPath;
  String? keyPath;
  String? reverseProxyHeader;

  static const String helpText = '''
用法: dart bin/serve.dart [选项]

选项:
  --host <addr>          监听地址（默认 127.0.0.1）
  --port <port>          端口（默认 8787）
  --token <token>        用户配置访问 Token（首次启动；不推荐放命令行，建议用 FORGEAI_ACCESS_TOKEN 环境变量）
  --project-root <path>  打开/创建项目根目录
  --web-root <path>      网页资源目录（包含 console.html）
  --data-dir <path>      数据目录（默认 ./forgeai_data，亦可用 FORGEAI_DATA_DIR）
  --confirm-lan          确认绑定到 0.0.0.0（暴露到网络）
  --https                启用 HTTPS（需同时提供 --cert 与 --key）
  --cert <path>          HTTPS 证书链 PEM 路径
  --key <path>           HTTPS 私钥 PEM 路径
  --reverse-proxy-header <name>  反向代理传递真实 IP 的请求头（如 X-Forwarded-For）
  --status               查看访问地址与 Token 提示
  --regen-token          重新生成 Token
  --stop                 停止服务（向运行实例发送信号）
  -h, --help             显示帮助
''';

  static _Options parse(List<String> args) {
    final _Options o = _Options();
    for (int i = 0; i < args.length; i++) {
      final String a = args[i];
      switch (a) {
        case '-h':
        case '--help':
          o.help = true;
          break;
        case '--status':
          o.status = true;
          break;
        case '--regen-token':
          o.regenToken = true;
          break;
        case '--confirm-lan':
          o.lanConfirmed = true;
          break;
        case '--stop':
          o.stop = true;
          break;
        case '--host':
          if (i + 1 < args.length) o.host = args[++i];
          break;
        case '--port':
          if (i + 1 < args.length) o.port = int.tryParse(args[++i]) ?? 8787;
          break;
        case '--token':
          if (i + 1 < args.length) o.token = args[++i];
          break;
        case '--project-root':
          if (i + 1 < args.length) o.projectRoot = args[++i];
          break;
        case '--web-root':
          if (i + 1 < args.length) o.webRoot = args[++i];
          break;
        case '--data-dir':
          if (i + 1 < args.length) o.dataDir = args[++i];
          break;
        case '--https':
          o.https = true;
          break;
        case '--cert':
          if (i + 1 < args.length) o.certPath = args[++i];
          break;
        case '--key':
          if (i + 1 < args.length) o.keyPath = args[++i];
          break;
        case '--reverse-proxy-header':
          if (i + 1 < args.length) o.reverseProxyHeader = args[++i];
          break;
      }
    }
    // Token 优先从环境变量读取，避免出现在命令行历史。
    o.token ??= Platform.environment['FORGEAI_ACCESS_TOKEN'];
    return o;
  }
}