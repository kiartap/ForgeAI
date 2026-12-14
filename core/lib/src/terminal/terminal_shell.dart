import 'dart:async';

/// Unified terminal abstraction (3.4): start / write / resize / onOutput / kill.
///
/// Android embeds a Termux environment; Windows uses PowerShell/cmd;
/// Linux uses bash. The UI and agents only talk to this interface.
abstract class TerminalShell {
  String get id;

  /// Start the shell process.
  Future<void> start({String? cwd, String? shell});

  /// Write to stdin.
  void write(String input);

  /// Resize the pseudo terminal.
  void resize({required int cols, required int rows});

  /// Emits combined output (stdout + stderr). Stderr lines are tagged.
  Stream<TerminalOutput> get onOutput;

  /// Kill the shell process.
  Future<void> kill();

  /// Whether the shell is currently running.
  bool get isRunning;
}

class TerminalOutput {
  final String text;
  final bool isError;
  const TerminalOutput(this.text, {this.isError = false});
}

/// Result of a terminated command (exit code + error stream), unified for
/// agent consumption and UI display (3.4).
class TerminalExit {
  final int exitCode;
  final String? error;
  const TerminalExit(this.exitCode, [this.error]);
  bool get ok => exitCode == 0;
}