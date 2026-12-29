import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'models.dart';

class PickedFileData {
  const PickedFileData({
    required this.name,
    required this.mimeType,
    required this.size,
    required this.base64,
  });

  final String name;
  final String mimeType;
  final int size;
  final String base64;
}

class NotificationTarget {
  const NotificationTarget({required this.engine, required this.sessionId});
  final String engine;
  final String sessionId;
}

class PhoneControlStatus {
  const PhoneControlStatus({
    required this.sdkInt,
    required this.android14Supported,
    required this.shizukuInstalled,
    required this.suiDetected,
    required this.binderAlive,
    required this.permissionGranted,
    required this.serviceBound,
    required this.ready,
    required this.detail,
    this.privilegedUid,
    this.scopeLimit,
    this.activeOwners = 0,
  });

  final int sdkInt;
  final bool android14Supported;
  final bool shizukuInstalled;
  final bool suiDetected;
  final bool binderAlive;
  final bool permissionGranted;
  final bool serviceBound;
  final bool ready;
  final String detail;
  final int? privilegedUid;
  final int? scopeLimit;
  final int activeOwners;

  factory PhoneControlStatus.fromMap(Map<Object?, Object?> m) => PhoneControlStatus(
        sdkInt: (m['sdkInt'] as num?)?.toInt() ?? 0,
        android14Supported: m['android14Supported'] == true,
        shizukuInstalled: m['shizukuInstalled'] == true,
        suiDetected: m['suiDetected'] == true,
        binderAlive: m['binderAlive'] == true,
        permissionGranted: m['permissionGranted'] == true,
        serviceBound: m['serviceBound'] == true,
        ready: m['ready'] == true,
        detail: '${m['detail'] ?? ''}',
        privilegedUid: (m['privilegedUid'] as num?)?.toInt(),
        scopeLimit: (m['scopeLimit'] as num?)?.toInt(),
        activeOwners: (m['activeOwners'] as num?)?.toInt() ?? 0,
      );
}

class PhoneApprovalRequest {
  const PhoneApprovalRequest({
    required this.approvalId,
    required this.action,
    required this.packageName,
    required this.title,
    required this.detail,
    required this.timeoutMs,
    required this.receivedAtMs,
  });

  final String approvalId;
  final String action;
  final String packageName;
  final String title;
  final String detail;
  final int timeoutMs;
  final int receivedAtMs;

  factory PhoneApprovalRequest.fromMap(Map<Object?, Object?> m) => PhoneApprovalRequest(
        approvalId: '${m['approvalId'] ?? ''}',
        action: '${m['action'] ?? ''}',
        packageName: '${m['packageName'] ?? ''}',
        title: '${m['title'] ?? '기기 제어 승인 필요'}',
        detail: '${m['detail'] ?? ''}',
        timeoutMs: (m['timeoutMs'] as num?)?.toInt() ?? 30000,
        receivedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
}

/// Platform channel bridge to Android native security, notifications, picker, Shizuku phone control & Termux helpers.
class PlatformBridge {
  static const _channel = MethodChannel('io.github.crashedsystem.agent_bridge/platform');

  static const channelTurns = 'agent_bridge.turns';
  static const channelApprovals = 'agent_bridge.approvals';

  void Function(NotificationTarget target)? _onNotifTap;
  void Function(PhoneApprovalRequest req)? _onPhoneApproval;
  void Function(String approvalId)? _onPhoneApprovalExpired;
  void Function(PhoneControlStatus status)? _onPhoneStatus;
  bool _handlerInstalled = false;

  void _ensureMethodCallHandler() {
    if (!isAndroid || _handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (call.method == 'onNotificationTap' && _onNotifTap != null && args is Map) {
        final engine = args['engine'] as String?;
        final sid = args['sessionId'] as String?;
        if (engine != null && sid != null && engine.isNotEmpty && sid.isNotEmpty) {
          _onNotifTap!(NotificationTarget(engine: engine, sessionId: sid));
        }
      } else if (call.method == 'onPhoneApprovalRequest' && _onPhoneApproval != null && args is Map) {
        _onPhoneApproval!(PhoneApprovalRequest.fromMap(args));
      } else if (call.method == 'onPhoneApprovalExpired' && _onPhoneApprovalExpired != null && args is Map) {
        final id = args['approvalId'] as String?;
        if (id != null && id.isNotEmpty) _onPhoneApprovalExpired!(id);
      } else if (call.method == 'onPhoneStatusChanged' && _onPhoneStatus != null && args is Map) {
        _onPhoneStatus!(PhoneControlStatus.fromMap(args));
      }
    });
  }

  void setNotificationTapHandler(void Function(NotificationTarget target)? onTap) {
    _onNotifTap = onTap;
    _ensureMethodCallHandler();
  }

  void setPhoneApprovalHandlers({
    void Function(PhoneApprovalRequest req)? onRequest,
    void Function(String approvalId)? onExpired,
    void Function(PhoneControlStatus status)? onStatusChanged,
  }) {
    _onPhoneApproval = onRequest;
    _onPhoneApprovalExpired = onExpired;
    _onPhoneStatus = onStatusChanged;
    _ensureMethodCallHandler();
  }

  bool get isAndroid {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasAllFilesAccess() async {
    if (!isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('hasAllFilesAccess')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openAllFilesSettings() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('openAllFilesSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasNotificationPermission() async {
    if (!isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('hasNotificationPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!isAndroid) return true;
    try {
      return (await _channel.invokeMethod<bool>('requestNotificationPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openNotificationSettings() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('openNotificationSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> showNotification({
    required int id,
    required String channel,
    required String title,
    required String body,
    String? engine,
    String? sessionId,
  }) async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('showNotification', {
            'id': id,
            'channel': channel,
            'title': title,
            'body': body,
            'engine': ?engine,
            'sessionId': ?sessionId,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> cancelAlertNotifications() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('cancelAlertNotifications');
    } catch (_) {}
  }

  Future<NotificationTarget?> consumePendingNotificationTap() async {
    if (!isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('consumePendingNotificationTap');
      if (raw == null) return null;
      final eng = raw['engine'] as String?;
      final sid = raw['sessionId'] as String?;
      if (eng != null && sid != null && eng.isNotEmpty && sid.isNotEmpty) {
        return NotificationTarget(engine: eng, sessionId: sid);
      }
    } catch (_) {}
    return null;
  }

  Future<bool> isTermuxInstalled() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('isTermuxInstalled')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> launchTermux() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('launchTermux')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<PickedFileData?> pickAttachment({String mime = 'image/*'}) async {
    if (!isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('pickAttachment', {'mime': mime});
      if (raw == null) return null;
      return PickedFileData(
        name: '${raw['name'] ?? 'file'}',
        mimeType: '${raw['mimeType'] ?? 'application/octet-stream'}',
        size: (raw['size'] as num?)?.toInt() ?? 0,
        base64: '${raw['base64'] ?? ''}',
      );
    } catch (_) {
      return null;
    }
  }

  Future<BrokerCredentials?> readCredentials() async {
    if (!isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<String>('readCredentials');
      if (raw == null || raw.isEmpty) return null;
      final parsed = jsonDecode(raw);
      if (parsed is Map) {
        return BrokerCredentials.fromStoredJson(parsed.cast<String, Object?>());
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveCredentials(BrokerCredentials creds) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('saveCredentials', {
        'json': jsonEncode(creds.toJson()),
      });
    } catch (_) {}
  }

  Future<void> clearCredentials() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('clearCredentials');
    } catch (_) {}
  }

  Future<Map<String, Object?>> readPrefs() async {
    if (!isAndroid) return {};
    try {
      final raw = await _channel.invokeMethod<String>('readPrefs');
      if (raw == null || raw.isEmpty) return {};
      final parsed = jsonDecode(raw);
      if (parsed is Map) return parsed.cast<String, Object?>();
    } catch (_) {}
    return {};
  }

  Future<void> savePrefs(Map<String, Object?> prefs) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('savePrefs', {'json': jsonEncode(prefs)});
    } catch (_) {}
  }

  Future<void> startKeepAlive({required String title, required String text}) async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('startKeepAlive', {'title': title, 'text': text});
    } catch (_) {}
  }

  Future<void> stopKeepAlive() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('stopKeepAlive');
    } catch (_) {}
  }

  // Shizuku + VirtualDisplay phone control bridge
  Future<PhoneControlStatus?> getPhoneStatus() async {
    if (!isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('phoneGetStatus');
      if (raw == null) return null;
      return PhoneControlStatus.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> openShizukuApp() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('phoneOpenShizuku')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestShizukuPermission() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('phoneRequestShizukuPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, Object?>> probePhoneDisplay() async {
    if (!isAndroid) {
      return {'ok': false, 'message': 'Android 14+ 기기에서만 지원됩니다.'};
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('phoneProbe');
      if (raw == null) return {'ok': false, 'message': '응답 없음'};
      return raw.map((k, v) => MapEntry('$k', v));
    } catch (e) {
      return {'ok': false, 'message': '$e'};
    }
  }

  Future<bool> releasePhoneDisplays() async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('phoneReleaseAll')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, Object?>> invokePhoneTool(String name, Map<String, Object?> args) async {
    if (!isAndroid) {
      return {
        'ok': false,
        'error': 'displayUnsupported',
        'text': 'Android 14+ 기기에서만 백그라운드 기기 제어 도구를 실행할 수 있습니다.',
        'handoffRequired': true,
      };
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>('phoneInvokeTool', {
        'name': name,
        'args': args,
      });
      if (raw == null) return {'ok': false, 'text': '기기 제어 응답 없음'};
      return raw.map((k, v) => MapEntry('$k', v));
    } catch (e) {
      return {'ok': false, 'text': '기기 제어 호출 실패: $e'};
    }
  }

  Future<bool> respondPhoneApproval(String approvalId, String choice) async {
    if (!isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('phoneRespondApproval', {
            'approvalId': approvalId,
            'choice': choice,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> endPhoneTurn() async {
    if (!isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('phoneEndTurn');
    } catch (_) {}
  }
}
