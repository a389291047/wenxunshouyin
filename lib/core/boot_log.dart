import 'dart:io';

/// 启动黑匣子（v3.3.301b）：把启动链路每一步和未捕获异常落盘，
/// 现场白屏时把日志文件发回来即可定位卡在哪一步。
/// 位置：Windows %APPDATA%\稳讯收银\boot.log
///       macOS ~/Library/Application Support/稳讯收银/boot.log
class BootLog {
  static File? _file;
  static bool _failed = false; // 日志自身出错就静默放弃，绝不能反过来影响启动

  static Future<File?> _resolve() async {
    if (_file != null) return _file;
    try {
      Directory dir;
      if (Platform.isWindows) {
        final appdata = Platform.environment['APPDATA'];
        if (appdata == null || appdata.isEmpty) return null;
        dir = Directory('$appdata\\稳讯收银');
      } else if (Platform.isMacOS) {
        final home = Platform.environment['HOME'];
        if (home == null || home.isEmpty) return null;
        dir = Directory('$home/Library/Application Support/稳讯收银');
      } else {
        return null;
      }
      if (!await dir.exists()) await dir.create(recursive: true);
      final f = File('${dir.path}${Platform.pathSeparator}boot.log');
      // 超过 200KB 直接重开，避免无限膨胀
      try {
        final st = await f.stat();
        if (st.size > 200 * 1024) await f.delete();
      } catch (_) {}
      _file = f;
      return f;
    } catch (_) {
      return null;
    }
  }

  /// 追加一行（带秒级时间戳）；任何失败都吞掉
  static Future<void> write(String msg) async {
    if (_failed) return;
    try {
      final f = await _resolve();
      if (f == null) {
        _failed = true;
        return;
      }
      final t = DateTime.now();
      final two = (int n) => n.toString().padLeft(2, '0');
      final line =
          '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}  $msg\n';
      await f.writeAsString(line, mode: FileMode.append);
    } catch (_) {
      _failed = true;
    }
  }

  /// 同步版（启动极早期 / zone 回调里用不了 await 时兜底）
  static void writeSync(String msg) {
    write(msg);
  }
}
