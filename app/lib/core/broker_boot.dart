import 'dart:convert';
import 'dart:io';

import 'models.dart';

enum BootPhase {
  connecting,
  ready,
  storageBlocked,
  keeperMissing,
  daemonSlow,
}

/// Shared-storage channel helper modelled directly on fterm's DaemonLauncher + DaemonBoot.
///
/// Protocol in `/sdcard/Download`:
///   agent-up      app -> keeper   "start broker & publish token"
///   agent-token   keeper -> app   JSON {"v":1,"host":"127.0.0.1","port":...,"token":...,"ts":...}
///   agent-alive   keeper -> app   heartbeat epoch every 15s (stale > 45s)
class SharedChannel {
  SharedChannel({this.dir = '/sdcard/Download'});

  final String dir;
  static const int keeperStaleSeconds = 45;

  String get upPath => '$dir/agent-up';
  String get tokenPath => '$dir/agent-token';
  String get alivePath => '$dir/agent-alive';

  bool keeperAlive({DateTime? now}) {
    try {
      final f = File(alivePath);
      if (!f.existsSync()) return false;
      final age = (now ?? DateTime.now()).difference(f.lastModifiedSync()).inSeconds;
      return age <= keeperStaleSeconds;
    } catch (_) {
      return false;
    }
  }

  bool requestStart() {
    try {
      final f = File(upPath);
      f.writeAsStringSync('1', flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  BrokerCredentials? readBeacon({DateTime? now}) {
    try {
      final f = File(tokenPath);
      if (!f.existsSync()) return null;
      final raw = f.readAsStringSync().trim();
      if (raw.isEmpty) return null;
      final parsed = jsonDecode(raw);
      if (parsed is! Map) return null;
      return BrokerCredentials.tryParseBeacon(
        parsed.cast<String, Object?>(),
        now: now,
      );
    } catch (_) {
      return null;
    }
  }

  void deleteBeacon() {
    try {
      final f = File(tokenPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}
