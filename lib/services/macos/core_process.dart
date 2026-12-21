import 'dart:async';
import 'dart:io' as io;

import '../../models/models.dart';

String macShellQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

String macAdminScript(String command) {
  final escaped = command.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  return 'do shell script "$escaped" with administrator privileges';
}

/// AppleScript exits right after launch. Its PID is not the core's PID.
class MacCoreProcess {
  MacCoreProcess._(this.pid);

  final int pid;

  static String launchCommand(String binary, List<String> args) {
    final command = [binary, ...args].map(macShellQuote).join(' ');
    // The core writes its own core.log. Do not inherit the AppleScript pipes.
    return '$command </dev/null >/dev/null 2>&1 & printf "%s" "\$!"';
  }

  static Future<MacCoreProcess> start(String binary, List<String> args) async {
    final script = macAdminScript(launchCommand(binary, args));
    try {
      return MacCoreProcess.fromLaunch(
        await io.Process.run('/usr/bin/osascript', ['-e', script]),
      );
    } on io.ProcessException catch (error) {
      throw CoreException('无法请求管理员权限：${error.message}');
    }
  }

  factory MacCoreProcess.fromLaunch(io.ProcessResult result) {
    if (result.exitCode != 0) {
      throw CoreException('管理员授权被取消或内核启动失败');
    }
    final pid = int.tryParse(result.stdout.toString().trim());
    if (pid == null || pid <= 1 || pid > 0x7fffffff) {
      throw CoreException('未获取到提权内核的进程号');
    }
    return MacCoreProcess._(pid);
  }

  Future<bool> get exited async {
    // A root-owned process can reject kill(pid, 0). Include our own PID so
    // that an empty/failed ps lookup is never mistaken for a clean exit.
    final io.ProcessResult result;
    try {
      result = await io.Process.run('/bin/ps', [
        '-p',
        '$pid,${io.pid}',
        '-o',
        'pid=',
        '-o',
        'state=',
      ]).timeout(const Duration(seconds: 1));
    } on io.ProcessException catch (error) {
      throw CoreException('无法查询提权内核状态：${error.message}');
    } on TimeoutException {
      throw CoreException('查询提权内核状态超时，请重试');
    }
    final rows = result.stdout.toString().trim().split('\n');
    var foundSelf = false;
    for (final row in rows) {
      final fields = row.trim().split(RegExp(r'\s+'));
      if (fields.length != 2) throw CoreException('无法读取提权内核进程状态');
      final number = int.tryParse(fields.first);
      if (number == pid) return fields.last.startsWith('Z');
      if (number == io.pid) foundSelf = true;
    }
    if (result.exitCode != 0 ||
        !foundSelf ||
        result.stderr.toString().trim().isNotEmpty) {
      throw CoreException('无法确认提权内核是否已退出，请重试');
    }
    return true;
  }

  Future<void> waitForExit({
    Duration timeout = const Duration(seconds: 16),
  }) async {
    final elapsed = Stopwatch()..start();
    while (!await exited) {
      if (elapsed.elapsed >= timeout) {
        throw CoreException('提权内核仍在退出，暂未启动新内核，请稍后重试');
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }
}
