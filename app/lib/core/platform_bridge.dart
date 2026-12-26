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

/// Platform channel bridge to Android native security, picker & Termux helpers.
class PlatformBridge {
  static const _channel = MethodChannel('io.github.crashedsystem.agent_bridge/platform');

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
}
