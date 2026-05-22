import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;

/// K1 로컬 SQLite DB - 모든 이벤트/생산 기록의 원본 저장소.
/// 중계서버 상태와 무관하게 데이터를 영구 보존한다.
/// synced = 0인 레코드만 추려서 중계서버에 전송하고,
/// 전송 성공 시 synced = 1로 표시.
class LocalDbService {
  static final LocalDbService _instance = LocalDbService._internal();
  static LocalDbService get instance => _instance;
  LocalDbService._internal();

  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    _db = await _initDb();
    return _db!;
  }

  Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, 'k1_local.db');
    debugPrint('[LocalDB] Opening database at $path');

    return openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            event_id TEXT UNIQUE NOT NULL,
            timestamp TEXT NOT NULL,
            event_type TEXT NOT NULL,
            basket_index INTEGER,
            menu_name TEXT,
            details TEXT,
            synced INTEGER DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE production (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            record_id TEXT UNIQUE NOT NULL,
            timestamp TEXT NOT NULL,
            menu_name TEXT NOT NULL,
            cook_time_sec INTEGER NOT NULL,
            overcook_time_sec INTEGER DEFAULT 0,
            basket_index INTEGER,
            synced INTEGER DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
        await db.execute('CREATE INDEX idx_events_synced ON events(synced)');
        await db.execute('CREATE INDEX idx_production_synced ON production(synced)');
        await db.execute('CREATE INDEX idx_events_timestamp ON events(timestamp)');
        await db.execute('CREATE INDEX idx_production_timestamp ON production(timestamp)');
      },
    );
  }

  // ── Events ──

  /// 이벤트를 로컬 DB에 저장 (synced = 0)
  Future<void> insertEvent(Map<String, dynamic> event) async {
    final db = await database;
    try {
      await db.insert('events', {
        'event_id': event['event_id'],
        'timestamp': event['timestamp'],
        'event_type': event['event_type'],
        'basket_index': event['basket_index'],
        'menu_name': event['menu_name'],
        'details': event['details'],
        'synced': 0,
        'created_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } catch (e) {
      debugPrint('[LocalDB] insertEvent error: $e');
    }
  }

  /// 미전송 이벤트 조회
  Future<List<Map<String, dynamic>>> getUnsyncedEvents({int limit = 100}) async {
    final db = await database;
    return db.query('events', where: 'synced = 0', orderBy: 'id ASC', limit: limit);
  }

  /// 전송 성공한 이벤트들을 synced = 1로 표시
  Future<void> markEventsSynced(List<String> eventIds) async {
    if (eventIds.isEmpty) return;
    final db = await database;
    final placeholders = eventIds.map((_) => '?').join(',');
    await db.rawUpdate(
      'UPDATE events SET synced = 1 WHERE event_id IN ($placeholders)',
      eventIds,
    );
  }

  // ── Production ──

  /// 생산 기록을 로컬 DB에 저장 (synced = 0)
  Future<void> insertProduction(Map<String, dynamic> record) async {
    final db = await database;
    try {
      await db.insert('production', {
        'record_id': record['record_id'],
        'timestamp': record['timestamp'],
        'menu_name': record['menu_name'],
        'cook_time_sec': record['cook_time_sec'],
        'overcook_time_sec': record['overcook_time_sec'] ?? 0,
        'basket_index': record['basket_index'],
        'synced': 0,
        'created_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } catch (e) {
      debugPrint('[LocalDB] insertProduction error: $e');
    }
  }

  /// 미전송 생산 기록 조회
  Future<List<Map<String, dynamic>>> getUnsyncedProduction({int limit = 100}) async {
    final db = await database;
    return db.query('production', where: 'synced = 0', orderBy: 'id ASC', limit: limit);
  }

  /// 전송 성공한 생산 기록들을 synced = 1로 표시
  Future<void> markProductionSynced(List<String> recordIds) async {
    if (recordIds.isEmpty) return;
    final db = await database;
    final placeholders = recordIds.map((_) => '?').join(',');
    await db.rawUpdate(
      'UPDATE production SET synced = 1 WHERE record_id IN ($placeholders)',
      recordIds,
    );
  }

  // ── Stats (로컬 통계 - 중계서버 없이도 확인 가능) ──

  /// 오늘 생산량
  Future<int> todayProductionCount() async {
    final db = await database;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    final result = await db.rawQuery(
      "SELECT COUNT(*) as cnt FROM production WHERE timestamp LIKE '$today%'",
    );
    return (result.first['cnt'] as int?) ?? 0;
  }

  /// 미전송 건수
  Future<Map<String, int>> pendingCounts() async {
    final db = await database;
    final events = await db.rawQuery('SELECT COUNT(*) as cnt FROM events WHERE synced = 0');
    final production = await db.rawQuery('SELECT COUNT(*) as cnt FROM production WHERE synced = 0');
    return {
      'events': (events.first['cnt'] as int?) ?? 0,
      'production': (production.first['cnt'] as int?) ?? 0,
    };
  }

  // ── Sync state ──

  /// 전송 완료된 생산 기록 수
  Future<int> syncedProductionCount() async {
    final db = await database;
    final result = await db.rawQuery('SELECT COUNT(*) as cnt FROM production WHERE synced = 1');
    return (result.first['cnt'] as int?) ?? 0;
  }

  /// 전송 완료된 이벤트 수
  Future<int> syncedEventCount() async {
    final db = await database;
    final result = await db.rawQuery('SELECT COUNT(*) as cnt FROM events WHERE synced = 1');
    return (result.first['cnt'] as int?) ?? 0;
  }

  /// 생산 기록 synced 플래그 전체 리셋 (Bridge DB 리셋 감지 시)
  Future<void> resetProductionSync() async {
    final db = await database;
    await db.rawUpdate('UPDATE production SET synced = 0 WHERE synced = 1');
    debugPrint('[LocalDB] Production sync flags reset');
  }

  /// 이벤트 synced 플래그 전체 리셋 (Bridge DB 리셋 감지 시)
  Future<void> resetEventSync() async {
    final db = await database;
    await db.rawUpdate('UPDATE events SET synced = 0 WHERE synced = 1');
    debugPrint('[LocalDB] Event sync flags reset');
  }

  // ── Cleanup ──

  /// 30일 이상 된 전송 완료 데이터 정리
  Future<void> cleanup({int keepDays = 30}) async {
    final db = await database;
    final cutoff = DateTime.now().subtract(Duration(days: keepDays)).toIso8601String();
    final deletedEvents = await db.delete('events', where: 'synced = 1 AND created_at < ?', whereArgs: [cutoff]);
    final deletedProd = await db.delete('production', where: 'synced = 1 AND created_at < ?', whereArgs: [cutoff]);
    if (deletedEvents > 0 || deletedProd > 0) {
      debugPrint('[LocalDB] Cleanup: removed $deletedEvents events, $deletedProd production records');
    }
  }

  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}
