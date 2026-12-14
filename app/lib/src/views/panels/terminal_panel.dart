import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../state/app_state.dart';

/// Embedded terminal panel (3.4): starts a local shell (Termux on Android,
/// PowerShell/cmd on Windows, bash on Linux) and streams output.
class TerminalPanel extends StatefulWidget {
  const TerminalPanel({super.key});

  @override
  State<TerminalPanel> createState() => _TerminalPanelState();
}

class _TerminalPanelState extends State<TerminalPanel> {
  Process? _process;
  final _output = StringBuffer();
  final _controller = TextEditingController();
  bool _running = false;

  Future<void> _start() async {
    final shell = Platform.isWindows ? 'cmd' : 'sh';
    final process = await Process.start(shell, [], workingDirectory: '/tmp');
    _process = process;
    setState(() => _running = true);
    process.stdout.transform(const SystemEncoding().decoder).listen((d) {
      setState(() => _output.write(d));
    });
    process.stderr.transform(const SystemEncoding().decoder).listen((d) {
      setState(() => _output.write('[stderr] $d'));
    });
    process.exitCode.then((code) {
      setState(() {
        _running = false;
        _output.writeln('--- exited with code $code ---');
      });
    });
  }

  void _send(String cmd) {
    _process?.stdin.writeln(cmd);
    setState(() => _output.writeln('> $cmd'));
    _controller.clear();
  }

  @override
  void dispose() {
    _process?.kill();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Text('终端', style: Theme.of(context).textTheme.titleSmall),
              const Spacer(),
              if (!_running)
                IconButton(icon: const Icon(Icons.play_arrow), onPressed: _start, tooltip: '启动 shell')
              else
                IconButton(icon: const Icon(Icons.stop), onPressed: () => _process?.kill(), tooltip: '终止'),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: Colors.black87,
            padding: const EdgeInsets.all(8),
            child: SingleChildScrollView(
              child: SelectableText(
                _output.isEmpty ? '(shell 未启动)' : _output.toString(),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Colors.greenAccent),
              ),
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(hintText: '输入命令…', isDense: true),
                onSubmitted: _running ? _send : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}