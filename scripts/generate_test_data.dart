import 'dart:convert';
import 'dart:io';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

/// 생산 기록 (한 마리 단위)
class ProductionRecord {
  final DateTime timestamp;
  final String menuName;
  final int cookTime;
  final int overcookTime;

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
}

/// 하루 생산 데이터
class DailyProductionData {
  final String date;
  final List<ProductionRecord> records;

  DailyProductionData({
    required this.date,
    required this.records,
  });

  Map<String, dynamic> toJson() => {
        'date': date,
        'records': records.map((r) => r.toJson()).toList(),
      };
}

void main() async {
  print('테스트 데이터 생성 시작...');

  // 오늘 날짜
  final today = DateTime.now();
  final dateString = DateFormat('yyyy-MM-dd').format(today);
  
  // 메뉴 목록
  final menus = [
    '순살+허니',
    '한마리+간장',
    '한마리+허니갈릭',
    '순살+후라이드/양념',
    '순살+간장',
    '스틱+레드',
    '싱글윙+간장',
    '한마리+간장',
    '윙박스+레드',
    '순살+레드',
    '한마리+레드',
    '윙박스+간장',
    '싱글윙+레드',
    '스틱+간장',
    '콤보+간장',
    '콤보+레드',
    '순살+허니갈릭',
    '한마리+후라이드/양념',
  ];

  // 메뉴별 조리 시간 (초)
  final cookTimes = {
    '순살+허니': 450,
    '한마리+간장': 600,
    '한마리+허니갈릭': 600,
    '순살+후라이드/양념': 480,
    '순살+간장': 480,
    '스틱+레드': 1020,
    '싱글윙+간장': 1080,
    '윙박스+레드': 1080,
    '순살+레드': 480,
    '한마리+레드': 600,
    '윙박스+간장': 1080,
    '싱글윙+레드': 1080,
    '스틱+간장': 1020,
    '콤보+간장': 900,
    '콤보+레드': 900,
    '순살+허니갈릭': 480,
    '한마리+후라이드/양념': 660,
  };

  final records = <ProductionRecord>[];
  final random = DateTime.now().millisecondsSinceEpoch;

  // 120마리 생성 (100마리 이상)
  final totalCount = 120;
  
  // 시간대별 분산 (6시 ~ 22시)
  for (int i = 0; i < totalCount; i++) {
    // 랜덤 시간대 (6시 ~ 22시)
    final hour = 6 + (i * 17 / totalCount).floor() + (i % 3);
    final minute = (i * 59 / totalCount).floor() % 60;
    final second = (i * 59) % 60;
    
    final timestamp = DateTime(
      today.year,
      today.month,
      today.day,
      hour.clamp(6, 22),
      minute,
      second,
    );

    // 메뉴 선택 (인기 메뉴에 더 많이 배분)
    final menuIndex = (i + random) % menus.length;
    final menuName = menus[menuIndex];
    final baseCookTime = cookTimes[menuName] ?? 600;

    // 조리 시간에 약간의 변동 추가
    final cookTime = baseCookTime + ((i * 17) % 30) - 15;

    // 10% 확률로 오버쿡 발생 (5~20초)
    final hasOvercook = (i + random) % 10 == 0;
    final overcookTime = hasOvercook ? 5 + ((i * 7) % 15) : 0;

    records.add(ProductionRecord(
      timestamp: timestamp,
      menuName: menuName,
      cookTime: cookTime,
      overcookTime: overcookTime,
    ));
  }

  // 시간순 정렬
  records.sort((a, b) => a.timestamp.compareTo(b.timestamp));

  final data = DailyProductionData(
    date: dateString,
    records: records,
  );

  // 파일 저장 경로
  final directory = await getApplicationDocumentsDirectory();
  final productionDir = Directory('${directory.path}/production_data');
  if (!await productionDir.exists()) {
    await productionDir.create(recursive: true);
  }
  
  final filePath = '${productionDir.path}/production_$dateString.json';
  final file = File(filePath);
  final content = jsonEncode(data.toJson());
  await file.writeAsString(content);

  // 통계 출력
  final menuCounts = <String, int>{};
  int totalOvercook = 0;
  for (final record in records) {
    menuCounts[record.menuName] = (menuCounts[record.menuName] ?? 0) + 1;
    if (record.overcookTime > 0) totalOvercook++;
  }

  print('✅ 테스트 데이터 생성 완료!');
  print('📁 파일 경로: $filePath');
  print('📊 총 생산량: ${records.length}마리');
  print('⏰ 시간대: ${records.first.timestamp.hour}시 ~ ${records.last.timestamp.hour}시');
  print('🔥 오버쿡 발생: $totalOvercook건');
  print('\n📋 메뉴별 생산량:');
  final sortedMenus = menuCounts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final entry in sortedMenus) {
    print('  - ${entry.key}: ${entry.value}마리');
  }
}
