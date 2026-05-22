import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';

/// 로그 타입 enum
enum LogType {
  info,     // 일반 정보
  command,  // 명령어 전송
  response, // 응답 수신
  error,    // 에러
  warning,  // 경고
  system,   // 시스템 이벤트
}

/// 로그 항목 모델
class LogEntry {
  final DateTime timestamp;
  final LogType type;
  final String message;
  final String? details;

  LogEntry({
    required this.timestamp,
    required this.type,
    required this.message,
    this.details,
  });

  String get typeString {
    switch (type) {
      case LogType.info:
        return 'INFO';
      case LogType.command:
        return 'CMD';
      case LogType.response:
        return 'RES';
      case LogType.error:
        return 'ERR';
      case LogType.warning:
        return 'WARN';
      case LogType.system:
        return 'SYS';
    }
  }

  String toLogString() {
    final timeStr = DateFormat('HH:mm:ss.SSS').format(timestamp);
    final detailStr = details != null ? ' | $details' : '';
    return '[$timeStr] [$typeString] $message$detailStr';
  }

  @override
  String toString() => toLogString();
}

/// 로그 서비스 - 싱글톤 패턴
class LogService {
  static final LogService _instance = LogService._internal();
  static LogService get instance => _instance;

  LogService._internal();

  File? _logFile;
  String? _currentLogFilePath;
  final List<LogEntry> _logs = [];
  final _logStreamController = StreamController<LogEntry>.broadcast();
  bool _initialized = false;

  /// 로그 스트림 (UI에서 실시간 업데이트용)
  Stream<LogEntry> get logStream => _logStreamController.stream;

  /// 현재 세션의 모든 로그
  List<LogEntry> get logs => List.unmodifiable(_logs);

  /// 현재 로그 파일 경로
  String? get currentLogFilePath => _currentLogFilePath;

  /// 초기화 - 앱 시작 시 호출
  Future<void> initialize() async {
    if (_initialized) return;

    try {
      final directory = await _getLogDirectory();
      final now = DateTime.now();
      final dateFolder = DateFormat('yyyy-MM-dd').format(now);
      final fileName = DateFormat('yyyy-MM-dd_HHmmss').format(now);

      // 날짜별 폴더 생성
      final dateFolderPath = '${directory.path}/$dateFolder';
      final dateDir = Directory(dateFolderPath);
      if (!await dateDir.exists()) {
        await dateDir.create(recursive: true);
      }

      // 로그 파일 생성
      _currentLogFilePath = '$dateFolderPath/$fileName.log';
      _logFile = File(_currentLogFilePath!);
      await _logFile!.create();

      _initialized = true;

      // 시작 로그 기록
      log(LogType.system, '=== 프로그램 시작 ===');
      log(LogType.system, '로그 파일: $_currentLogFilePath');

      debugPrint('LogService 초기화 완료: $_currentLogFilePath');
    } catch (e) {
      debugPrint('LogService 초기화 실패: $e');
    }
  }

  /// 로그 디렉토리 가져오기
  Future<Directory> _getLogDirectory() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    final logDir = Directory('${appDocDir.path}/K1_Logs');
    if (!await logDir.exists()) {
      await logDir.create(recursive: true);
    }
    return logDir;
  }

  /// 로그 기록
  void log(LogType type, String message, {String? details}) {
    final entry = LogEntry(
      timestamp: DateTime.now(),
      type: type,
      message: message,
      details: details,
    );

    _logs.add(entry);
    _logStreamController.add(entry);

    // 파일에 기록
    _writeToFile(entry);

    // 디버그 출력
    debugPrint(entry.toLogString());
  }

  /// 파일에 로그 기록
  Future<void> _writeToFile(LogEntry entry) async {
    if (_logFile == null) return;

    try {
      await _logFile!.writeAsString(
        '${entry.toLogString()}\n',
        mode: FileMode.append,
      );
    } catch (e) {
      debugPrint('로그 파일 기록 실패: $e');
    }
  }

  /// 편의 메서드들
  void info(String message, {String? details}) =>
      log(LogType.info, message, details: details);

  void command(String message, {String? details}) =>
      log(LogType.command, message, details: details);

  void response(String message, {String? details}) =>
      log(LogType.response, message, details: details);

  void error(String message, {String? details}) =>
      log(LogType.error, message, details: details);

  void warning(String message, {String? details}) =>
      log(LogType.warning, message, details: details);

  void system(String message, {String? details}) =>
      log(LogType.system, message, details: details);

  /// 날짜별 로그 폴더 목록 가져오기
  Future<List<String>> getLogFolders() async {
    try {
      final logDir = await _getLogDirectory();
      final folders = <String>[];

      await for (final entity in logDir.list()) {
        if (entity is Directory) {
          folders.add(entity.path.split(Platform.pathSeparator).last);
        }
      }

      folders.sort((a, b) => b.compareTo(a)); // 최신 날짜가 먼저
      return folders;
    } catch (e) {
      debugPrint('로그 폴더 목록 가져오기 실패: $e');
      return [];
    }
  }

  /// 특정 날짜의 로그 파일 목록 가져오기
  Future<List<String>> getLogFiles(String dateFolder) async {
    try {
      final logDir = await _getLogDirectory();
      final dateDir = Directory('${logDir.path}/$dateFolder');
      final files = <String>[];

      if (await dateDir.exists()) {
        await for (final entity in dateDir.list()) {
          if (entity is File && entity.path.endsWith('.log')) {
            files.add(entity.path.split(Platform.pathSeparator).last);
          }
        }
      }

      files.sort((a, b) => b.compareTo(a)); // 최신 파일이 먼저
      return files;
    } catch (e) {
      debugPrint('로그 파일 목록 가져오기 실패: $e');
      return [];
    }
  }

  /// 특정 로그 파일 내용 읽기
  Future<String> readLogFile(String dateFolder, String fileName) async {
    try {
      final logDir = await _getLogDirectory();
      final file = File('${logDir.path}/$dateFolder/$fileName');
      if (await file.exists()) {
        return await file.readAsString();
      }
      return '파일을 찾을 수 없습니다.';
    } catch (e) {
      return '파일 읽기 실패: $e';
    }
  }

  /// 현재 세션 로그 지우기 (메모리만)
  void clearCurrentLogs() {
    _logs.clear();
  }

  /// 종료
  Future<void> dispose() async {
    log(LogType.system, '=== 프로그램 종료 ===');
    await _logStreamController.close();
  }
}
