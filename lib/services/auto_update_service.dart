import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// Bridge 서버에서 K1 앱의 최신 버전을 확인하고 자동 업데이트하는 서비스.
/// Android 전용 - Windows에서는 무시됨.
class AutoUpdateService {
  static final AutoUpdateService _instance = AutoUpdateService._internal();
  static AutoUpdateService get instance => _instance;
  AutoUpdateService._internal();

  String _bridgeUrl = '';
  String _currentVersion = '1.0.0';
  final HttpClient _httpClient = HttpClient();

  void configure({
    required String bridgeUrl,
    required String currentVersion,
  }) {
    _bridgeUrl = bridgeUrl.endsWith('/')
        ? bridgeUrl.substring(0, bridgeUrl.length - 1)
        : bridgeUrl;
    _currentVersion = currentVersion;
  }

  /// 앱 시작 시 호출 - 새 버전이 있으면 업데이트 다이얼로그 표시
  Future<void> checkForUpdate(BuildContext context) async {
    if (!Platform.isAndroid) return;

    try {
      final versionInfo = await _fetchVersionInfo();
      if (versionInfo == null) return;

      final serverVersion = versionInfo['version'] as String?;
      if (serverVersion == null) return;

      if (_isNewerVersion(serverVersion, _currentVersion)) {
        if (!context.mounted) return;
        _showUpdateDialog(context, versionInfo);
      }
    } catch (_) {
      // 업데이트 확인 실패는 무시 (네트워크 문제 등)
    }
  }

  Future<Map<String, dynamic>?> _fetchVersionInfo() async {
    try {
      final uri = Uri.parse('$_bridgeUrl/api/app/version');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        return jsonDecode(body) as Map<String, dynamic>;
      }
    } catch (_) {}
    return null;
  }

  bool _isNewerVersion(String server, String current) {
    final sParts = server.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final cParts = current.split('.').map((s) => int.tryParse(s) ?? 0).toList();

    while (sParts.length < 3) sParts.add(0);
    while (cParts.length < 3) cParts.add(0);

    for (int i = 0; i < 3; i++) {
      if (sParts[i] > cParts[i]) return true;
      if (sParts[i] < cParts[i]) return false;
    }
    return false;
  }

  void _showUpdateDialog(
    BuildContext context,
    Map<String, dynamic> versionInfo,
  ) {
    final version = versionInfo['version'] ?? '';
    final notes = versionInfo['release_notes'] ?? '';
    final sizeMb = versionInfo['apk_size_mb'];

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('업데이트 가능'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('새 버전: v$version'),
            if (sizeMb != null) Text('크기: ${(sizeMb as num).toStringAsFixed(1)} MB'),
            if (notes.toString().isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('변경 사항:', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(notes.toString()),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('나중에'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _downloadAndInstall(context);
            },
            child: const Text('업데이트'),
          ),
        ],
      ),
    );
  }

  Future<void> _downloadAndInstall(BuildContext context) async {
    try {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('APK 다운로드 중...'),
          duration: Duration(seconds: 30),
        ),
      );

      final uri = Uri.parse('$_bridgeUrl/api/app/download');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(
        const Duration(minutes: 5),
      );

      if (response.statusCode != 200) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('다운로드 실패'), backgroundColor: Colors.red),
          );
        }
        return;
      }

      final dir = await getTemporaryDirectory();
      final filePath = '${dir.path}/k1_update.apk';
      final file = File(filePath);
      final sink = file.openWrite();

      await response.pipe(sink);
      await sink.close();

      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
      }

      // Launch APK installer via Android intent
      await Process.run('am', [
        'start',
        '-a', 'android.intent.action.VIEW',
        '-t', 'application/vnd.android.package-archive',
        '-d', 'file://$filePath',
        '--grant-uri-permission',
      ]);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('업데이트 실패: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void dispose() {
    _httpClient.close();
  }
}
