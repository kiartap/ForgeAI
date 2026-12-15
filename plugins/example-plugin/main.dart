/// 最小 Dart 原生插件示例。
///
/// 插件不直接访问宿主内部对象，只通过宿主提供的 JSON-RPC 桥调用能力。
/// 此示例仅声明 notification 权限，未授权时无法调用任何需要权限的方法。

import 'dart:convert';
import 'dart:io';

void main() {
  // 插件入口：由宿主按 manifest.entry 加载。
  // 真实插件在此注册桥方法、订阅宿主事件；此处给出最小可运行骨架。
  final Map<String, dynamic> descriptor = <String, dynamic>{
    'plugin': 'com.forgeai.example',
    'api_version': 1,
    'status': 'initialized',
  };
  stdout.writeln(jsonEncode(descriptor));
}
