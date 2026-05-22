import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';
import 'bridge_service.dart';
import 'local_db_service.dart';

/// 생산 기록 (한 마리 단위)
class ProductionRecord {
  final DateTime timestamp;
  final String menuName;
  final int cookTime; // 총 조리 시간 (초)
  final int overcookTime; // 오버쿡 시간 (초), 0이면 오버쿡 없음

  ProductionRecord({
    required this.timestamp,
    required this.menuName,
    required this.cookTime,
    this.overcookTime = 0,
  });

  Map<String, dynamic> toJson() => {
        'timestamp': timestamp.toIso8601String(),
        'menuName': menuName,
        'cookTime': cookTime,
        'overcookTime': overcookTime,
      };

  factory ProductionRecord.fromJson(Map<String, dynamic> json) {
    return ProductionRecord(
      timestamp: DateTime.parse(json['timestamp'] as String),
      menuName: json['menuName'] as String,
      cookTime: json['cookTime'] as int,
      overcookTime: json['overcookTime'] as int? ?? 0,
    );
  }
  
  /// 오버쿡 발생 여부
  bool get hasOvercook => overcookTime > 0;
}

/// 하루 생산 데이터
class DailyProductionData {
  final String date; // yyyy-MM-dd 형식
  final List<ProductionRecord> records;

  DailyProductionData({
    required this.date,
    required this.records,
  });

  /// 총 생산량
  int get totalCount => records.length;

  /// 메뉴별 생산량
  Map<String, int> get countByMenu {
    final map = <String, int>{};
    for (final record in records) {
      map[record.menuName] = (map[record.menuName] ?? 0) + 1;
    }
    return map;
  }

  /// 부위별 생산량 (한마리, 순살, 콤보 등)
  Map<String, int> get countByPart {
    final map = <String, int>{};
    for (final record in records) {
      // "한마리+간장" -> "한마리" 추출
      final part = record.menuName.split('+').first.trim();
      map[part] = (map[part] ?? 0) + 1;
    }
    return map;
  }

  /// 시간대별 생산량 (0~23시)
  Map<int, int> get countByHour {
    final map = <int, int>{};
    for (final record in records) {
      final hour = record.timestamp.hour;
      map[hour] = (map[hour] ?? 0) + 1;
    }
    return map;
  }

  Map<String, dynamic> toJson() => {
        'date': date,
        'records': records.map((r) => r.toJson()).toList(),
      };

  factory DailyProductionData.fromJson(Map<String, dynamic> json) {
    return DailyProductionData(
      date: json['date'] as String,
      records: (json['records'] as List<dynamic>)
          .map((r) => ProductionRecord.fromJson(r as Map<String, dynamic>))
          .toList(),
    );
  }

  factory DailyProductionData.empty(String date) {
    return DailyProductionData(date: date, records: []);
  }
}

/// 생산 데이터 서비스 (싱글톤)
class ProductionDataService {
  static final ProductionDataService _instance =
      ProductionDataService._internal();
  factory ProductionDataService() => _instance;
  ProductionDataService._internal();

  static ProductionDataService get instance => _instance;

  DailyProductionData? _todayData;
  final _dataController = StreamController<DailyProductionData>.broadcast();

  /// 오늘 데이터 스트림
  Stream<DailyProductionData> get dataStream => _dataController.stream;

  /// 현재 데이터
  DailyProductionData? get todayData => _todayData;
  
  /// 오늘 날짜 문자열
  String get _todayDateString => DateFormat('yyyy-MM-dd').format(DateTime.now());

  /// 데이터 파일 경로
  Future<String> _getFilePath(String date) async {
    final directory = await getApplicationDocumentsDirectory();
    final productionDir = Directory('${directory.path}/production_data');
    if (!await productionDir.exists()) {
      await productionDir.create(recursive: true);
    }
    return '${productionDir.path}/production_$date.json';
  }

  /// 초기화 - 오늘 데이터 로드 + SQLite 보정
  Future<void> initialize() async {
    if (kIsWeb) {
      debugPrint('ProductionDataService: 웹에서는 파일 저장을 지원하지 않습니다.');
      _todayData = DailyProductionData.empty(_todayDateString);
      return;
    }

    await _loadTodayData();
    // JSON 파일에 있지만 SQLite에 누락된 기록을 보정 (sqflite 초기화 전 생성된 데이터 복구)
    await _backfillLocalDb();
  }

  /// JSON 파일의 생산 기록을 로컬 SQLite에 백필 (누락분만 추가)
  Future<void> _backfillLocalDb() async {
    if (_todayData == null || _todayData!.records.isEmpty) return;

    final localDb = LocalDbService.instance;
    int backfilled = 0;

    for (final record in _todayData!.records) {
      final recordId = '${record.timestamp.millisecondsSinceEpoch}_${record.menuName}';
      try {
        await localDb.insertProduction({
          'record_id': recordId,
          'timestamp': record.timestamp.toIso8601String(),
          'menu_name': record.menuName,
          'cook_time_sec': record.cookTime,
          'overcook_time_sec': record.overcookTime,
          'basket_index': null,
        });
        backfilled++;
      } catch (_) {
        // 이미 존재하면 무시 (ConflictAlgorithm.ignore)
      }
    }

    if (backfilled > 0) {
      debugPrint('ProductionDataService: SQLite 백필 완료 - $backfilled건 (중복은 무시됨)');
    }
  }

  /// 오늘 데이터 로드
  Future<void> _loadTodayData() async {
    final todayDate = _todayDateString;

    // 날짜가 바뀌었는지 확인
    if (_todayData != null && _todayData!.date != todayDate) {
      debugPrint('ProductionDataService: 날짜가 바뀌어 데이터 초기화');
      _todayData = null;
    }

    if (_todayData != null) return;

    try {
      final filePath = await _getFilePath(todayDate);
      final file = File(filePath);

      if (await file.exists()) {
        final content = await file.readAsString();
        final json = jsonDecode(content) as Map<String, dynamic>;
        _todayData = DailyProductionData.fromJson(json);
        debugPrint('ProductionDataService: 오늘 데이터 로드 완료 - ${_todayData!.totalCount}건');
      } else {
        // 파일이 없으면 빈 데이터로 초기화 (테스트 데이터 사용 안 함)
        _todayData = DailyProductionData.empty(todayDate);
        debugPrint('ProductionDataService: 오늘 데이터 파일 없음 - 빈 데이터로 초기화');
        await _saveData();
      }

      _dataController.add(_todayData!);
    } catch (e) {
      debugPrint('ProductionDataService: 데이터 로드 실패 - $e');
      _todayData = DailyProductionData.empty(todayDate);
      _dataController.add(_todayData!);
    }
  }

  /// 생산 기록 추가
  Future<void> addProduction({
    required String menuName,
    required int cookTime,
    int overcookTime = 0,
    int? basketIndex,
  }) async {
    await _loadTodayData();

    final record = ProductionRecord(
      timestamp: DateTime.now(),
      menuName: menuName,
      cookTime: cookTime,
      overcookTime: overcookTime,
    );

    _todayData = DailyProductionData(
      date: _todayData!.date,
      records: [..._todayData!.records, record],
    );

    debugPrint('ProductionDataService: 생산 기록 추가 - $menuName (총 ${_todayData!.totalCount}건)');

    // 파일에 저장
    await _saveData();

    // Bridge 중계서버로 전송
    BridgeService.instance.sendProduction(
      recordId: '${record.timestamp.millisecondsSinceEpoch}_$menuName',
      timestamp: record.timestamp.toIso8601String(),
      menuName: menuName,
      cookTimeSec: cookTime,
      overcookTimeSec: overcookTime,
      basketIndex: basketIndex,
    );

    // 스트림 업데이트
    _dataController.add(_todayData!);
  }

  /// 데이터 저장
  Future<void> _saveData() async {
    if (kIsWeb || _todayData == null) return;

    try {
      final filePath = await _getFilePath(_todayData!.date);
      final file = File(filePath);
      final content = jsonEncode(_todayData!.toJson());
      await file.writeAsString(content);
      debugPrint('ProductionDataService: 데이터 저장 완료');
    } catch (e) {
      debugPrint('ProductionDataService: 데이터 저장 실패 - $e');
    }
  }

  /// 특정 날짜 데이터 로드
  Future<DailyProductionData?> loadDataByDate(String date) async {
    if (kIsWeb) return null;

    try {
      final filePath = await _getFilePath(date);
      final file = File(filePath);

      if (await file.exists()) {
        final content = await file.readAsString();
        final json = jsonDecode(content) as Map<String, dynamic>;
        return DailyProductionData.fromJson(json);
      }
    } catch (e) {
      debugPrint('ProductionDataService: $date 데이터 로드 실패 - $e');
    }
    return null;
  }

  /// 기간별 데이터 로드 (여러 날짜의 데이터를 합산)
  Future<PeriodProductionData> loadDataByPeriod(DateTime startDate, DateTime endDate) async {
    final records = <ProductionRecord>[];
    final dailyTotals = <String, int>{};

    var currentDate = startDate;
    while (!currentDate.isAfter(endDate)) {
      final dateString = DateFormat('yyyy-MM-dd').format(currentDate);

      // 오늘이면 캐시된 데이터 사용
      DailyProductionData? dailyData;
      if (dateString == _todayDateString && _todayData != null) {
        dailyData = _todayData;
      } else {
        dailyData = await loadDataByDate(dateString);
      }

      if (dailyData != null) {
        records.addAll(dailyData.records);
        dailyTotals[dateString] = dailyData.totalCount;
      } else {
        dailyTotals[dateString] = 0;
      }

      currentDate = currentDate.add(const Duration(days: 1));
    }

    return PeriodProductionData(
      startDate: startDate,
      endDate: endDate,
      records: records,
      dailyTotals: dailyTotals,
    );
  }

  /// 서비스 종료
  void dispose() {
    _dataController.close();
  }

  /// 테스트 데이터 생성 (개발용)
  /// 점심/저녁 피크에 몰리되, 가동시간(9~20) 기준 가동률/시간당 평균이 안정적으로 나오도록 생성
  /// - 기본: 시간당 30마리 깔고, 남는 물량으로 피크(12,13,18,19시) 보정
  /// - 목표: 가동시간당 평균 약 40마리/시, 가동률 80% 이상(대부분 시간대에 생산 발생)
  Future<int> generateTestData({int targetPerOperatingHour = 40}) async {
    final now = DateTime.now();
    final todayDate = _todayDateString;

    final menus = [
      '한마리+간장',
      '한마리+양념',
      '한마리+레드',
      '순살+간장',
      '순살+양념',
      '순살+레드',
      '콤보+간장',
      '콤보+양념',
      '윙+간장',
      '윙+양념',
    ];

    final records = <ProductionRecord>[];
    final random = DateTime.now().millisecondsSinceEpoch;

    // 시작 시간: 오늘 9시
    final startTime = DateTime(now.year, now.month, now.day, 9, 0, 0);
    
    // 종료 시간: 테스트 데이터는 점심/저녁에 몰리도록 21시까지 생성
    // (현재 시간이 21시 이후면 현재 시간까지)
    final endTime = now.hour >= 21
        ? now
        : DateTime(now.year, now.month, now.day, 21, 0, 0);

    // 가동시간(9~20)만 대상으로 평균을 맞춤 (UI의 가동시간당 지표와 일치)
    // 현재 시간이 9시 이전이면 9~20 전체를 기준으로 생성
    const operatingStartHour = 9;
    const operatingEndHour = 20; // 9~20 => 12시간 (UI 로직과 맞춤)
    final effectiveEndHour = now.hour < operatingStartHour
        ? operatingEndHour
        : (now.hour > operatingEndHour ? operatingEndHour : now.hour);

    final operatingHours = <int>[
      for (int h = operatingStartHour; h <= effectiveEndHour; h++) h
    ];
    final operatingHourCount = operatingHours.length;

    // 목표 총량 = (가동시간 수) * targetPerOperatingHour
    // (가동률 80%+를 위해 시간대별 최소 생산을 깔아둠)
    final targetTotal = operatingHourCount * targetPerOperatingHour;

    // 시간대별 기본 물량(30/시). 단, 운영시간이 짧아 targetTotal이 작은 경우 자동 축소.
    var basePerHour = 30;
    if (operatingHourCount > 0 && basePerHour * operatingHourCount > targetTotal) {
      basePerHour = (targetTotal / operatingHourCount).floor().clamp(1, 30);
    }

    final perHourPlan = <int, int>{for (final h in operatingHours) h: basePerHour};
    var remaining = targetTotal - (basePerHour * operatingHourCount);

    // 피크/숄더 시간대 정의 (점심: 12,13 / 저녁: 18,19)
    final peakHours = <int>[12, 13, 18, 19].where(perHourPlan.containsKey).toList();
    final shoulderHours = <int>[11, 14, 17, 20].where(perHourPlan.containsKey).toList();
    final otherHours = operatingHours
        .where((h) => !peakHours.contains(h) && !shoulderHours.contains(h))
        .toList();

    // 남은 물량은 피크 -> 숄더 -> 기타 순으로 라운드로빈 분배
    final buckets = <int>[...peakHours, ...shoulderHours, ...otherHours];
    if (buckets.isNotEmpty) {
      var idx = 0;
      while (remaining > 0) {
        final h = buckets[idx % buckets.length];
        perHourPlan[h] = (perHourPlan[h] ?? 0) + 1;
        remaining--;
        idx++;
      }
    }

    // 시간대별로 고르게(초 단위) 분산해 타임스탬프 생성
    for (final entry in perHourPlan.entries) {
      final hour = entry.key;
      final hourCount = entry.value;
      if (hourCount <= 0) continue;

      for (int j = 0; j < hourCount; j++) {
        // 1시간(3600초)을 hourCount로 나눠 균등 배치 + 약간의 지터(0~9초)
        final baseOffset = ((j * 3600) / hourCount).floor();
        final jitter = (random + hour * 97 + j * 13) % 10;
        var offsetSeconds = baseOffset + jitter;
        if (offsetSeconds >= 3600) offsetSeconds = 3599;

        var timestamp = DateTime(now.year, now.month, now.day, hour, 0, 0)
            .add(Duration(seconds: offsetSeconds));

        // 범위 보정
        if (timestamp.isBefore(startTime)) timestamp = startTime;
        if (timestamp.isAfter(endTime)) timestamp = endTime;

        // 랜덤 메뉴 선택
        final menuIndex = (random + hour * 31 + j * 7) % menus.length;
        final menuName = menus[menuIndex];

        // 조리시간 (180~240초)
        final cookTime = 180 + ((random + hour * 11 + j * 17) % 61);

        // 약 8% 확률로 오버쿡 발생
        final hasOvercook = (random + hour * 23 + j * 19) % 100 < 8;
        final overcookTime =
            hasOvercook ? 5 + ((random + hour * 19 + j * 29) % 26) : 0; // 5~30초

        records.add(ProductionRecord(
          timestamp: timestamp,
          menuName: menuName,
          cookTime: cookTime,
          overcookTime: overcookTime,
        ));
      }
    }

    // 시간순 정렬 (이미 정렬되어 있지만 안전을 위해)
    records.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    _todayData = DailyProductionData(
      date: todayDate,
      records: records,
    );

    await _saveData();
    _dataController.add(_todayData!);

    // Bridge 동기화용 로컬 DB에 저장 (30초 주기 배치 전송이 처리)
    final localDb = LocalDbService.instance;
    for (final record in records) {
      await localDb.insertProduction({
        'record_id': '${record.timestamp.millisecondsSinceEpoch}_${record.menuName}',
        'timestamp': record.timestamp.toIso8601String(),
        'menu_name': record.menuName,
        'cook_time_sec': record.cookTime,
        'overcook_time_sec': record.overcookTime,
        'basket_index': null,
      });
    }

    final actualCount = records.length;
    debugPrint('ProductionDataService: 테스트 데이터 생성 완료 - $actualCount건 (Bridge 동기화 대기)');
    return actualCount;
  }

  /// 데이터 초기화 (개발용)
  Future<void> clearData() async {
    final todayDate = _todayDateString;
    _todayData = DailyProductionData.empty(todayDate);
    await _saveData();
    _dataController.add(_todayData!);
    debugPrint('ProductionDataService: 데이터 초기화 완료');
  }
}

/// 기간별 생산 데이터 (여러 날짜 합산)
class PeriodProductionData {
  final DateTime startDate;
  final DateTime endDate;
  final List<ProductionRecord> records;
  final Map<String, int> dailyTotals; // 날짜별 총 생산량

  PeriodProductionData({
    required this.startDate,
    required this.endDate,
    required this.records,
    required this.dailyTotals,
  });

  /// 기간 일수
  int get periodDays => endDate.difference(startDate).inDays + 1;

  /// 총 생산량
  int get totalCount => records.length;

  /// 일평균 생산량
  double get dailyAverage => periodDays > 0 ? totalCount / periodDays : 0.0;

  /// 메뉴별 생산량
  Map<String, int> get countByMenu {
    final map = <String, int>{};
    for (final record in records) {
      map[record.menuName] = (map[record.menuName] ?? 0) + 1;
    }
    return map;
  }

  /// 부위별 생산량
  Map<String, int> get countByPart {
    final map = <String, int>{};
    for (final record in records) {
      final part = record.menuName.split('+').first.trim();
      map[part] = (map[part] ?? 0) + 1;
    }
    return map;
  }

  /// 시간대별 생산량 (0~23시, 모든 날짜 합산)
  Map<int, int> get countByHour {
    final map = <int, int>{};
    for (final record in records) {
      final hour = record.timestamp.hour;
      map[hour] = (map[hour] ?? 0) + 1;
    }
    return map;
  }

  /// 시간대별 일평균 생산량
  Map<int, double> get avgByHour {
    final hourlyTotal = countByHour;
    final map = <int, double>{};
    for (var hour = 0; hour < 24; hour++) {
      map[hour] = periodDays > 0 ? (hourlyTotal[hour] ?? 0) / periodDays : 0.0;
    }
    return map;
  }

  /// 오버쿡 발생 건수
  int get overcookCount => records.where((r) => r.hasOvercook).length;

  /// 오버쿡 발생 비율
  double get overcookRate => totalCount > 0 ? (overcookCount / totalCount * 100) : 0.0;

  /// 평균 오버쿡 시간
  double get avgOvercookTime {
    final overcookRecords = records.where((r) => r.hasOvercook).toList();
    if (overcookRecords.isEmpty) return 0.0;
    return overcookRecords.map((r) => r.overcookTime).reduce((a, b) => a + b) / overcookRecords.length;
  }
}
