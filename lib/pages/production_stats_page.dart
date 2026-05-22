import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';
import '../services/production_data_service.dart';

/// 기간 프리셋 타입
enum PeriodPreset {
  today,
  yesterday,
  last7Days,
  last30Days,
}

class ProductionStatsPage extends StatefulWidget {
  final double scale;

  const ProductionStatsPage({super.key, required this.scale});

  @override
  State<ProductionStatsPage> createState() => _ProductionStatsPageState();
}

class _ProductionStatsPageState extends State<ProductionStatsPage> {
  final ProductionDataService _dataService = ProductionDataService.instance;
  StreamSubscription<DailyProductionData>? _subscription;
  Timer? _updateTimer;

  // 기간 선택 관련
  PeriodPreset _selectedPreset = PeriodPreset.today;
  late DateTime _startDate;
  late DateTime _endDate;

  // 데이터
  PeriodProductionData? _currentPeriodData;
  DailyProductionData? _todayData; // 오늘 데이터 (항상 유지)

  // 로딩 상태
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _startDate = DateTime(now.year, now.month, now.day);
    _endDate = DateTime(now.year, now.month, now.day);

    initializeDateFormatting('ko_KR', null);

    _dataService.initialize();
    _loadPeriodData();
    _loadTodayData();

    _subscription = _dataService.dataStream.listen((data) {
      _todayData = data; // 오늘 데이터 항상 업데이트
      if (_selectedPreset == PeriodPreset.today) {
        _loadPeriodData();
      }
      if (mounted) setState(() {});
    });

    _updateTimer = Timer.periodic(const Duration(minutes: 1), (timer) {
      if (mounted && _selectedPreset == PeriodPreset.today) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _updateTimer?.cancel();
    super.dispose();
  }

  /// 오늘 데이터 로드
  Future<void> _loadTodayData() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final todayStr = DateFormat('yyyy-MM-dd').format(today);

    final data = await _dataService.loadDataByDate(todayStr);
    if (mounted) {
      setState(() {
        _todayData = data ?? DailyProductionData.empty(todayStr);
      });
    }
  }

  /// 기간 데이터 로드
  Future<void> _loadPeriodData() async {
    setState(() {
      _isLoading = true;
    });

    try {
      _currentPeriodData = await _dataService.loadDataByPeriod(_startDate, _endDate);
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  /// 프리셋 선택
  void _selectPreset(PeriodPreset preset) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    setState(() {
      _selectedPreset = preset;
      switch (preset) {
        case PeriodPreset.today:
          _startDate = today;
          _endDate = today;
          break;
        case PeriodPreset.yesterday:
          _startDate = today.subtract(const Duration(days: 1));
          _endDate = today.subtract(const Duration(days: 1));
          break;
        case PeriodPreset.last7Days:
          _startDate = today.subtract(const Duration(days: 6));
          _endDate = today;
          break;
        case PeriodPreset.last30Days:
          _startDate = today.subtract(const Duration(days: 29));
          _endDate = today;
          break;
      }
    });
    _loadPeriodData();
  }

  @override
  Widget build(BuildContext context) {
    final scale = widget.scale;

    return Container(
      color: const Color(0xFFF8FAFC),
      child: Padding(
        padding: EdgeInsets.all(20 * scale),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildAdvancedHeader(scale),
            SizedBox(height: 16 * scale),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: Color(0xFFE53935)))
                  : _buildMainContent(scale),
            ),
          ],
        ),
      ),
    );
  }

  /// 고급 분석 모드 헤더
  Widget _buildAdvancedHeader(double scale) {
    return Container(
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          _buildPresetButton(scale, '오늘', PeriodPreset.today),
          SizedBox(width: 8 * scale),
          _buildPresetButton(scale, '어제', PeriodPreset.yesterday),
          SizedBox(width: 8 * scale),
          _buildPresetButton(scale, '최근 7일', PeriodPreset.last7Days),
          SizedBox(width: 8 * scale),
          _buildPresetButton(scale, '최근 30일', PeriodPreset.last30Days),
          const Spacer(),
          // 실시간 표시
          if (_selectedPreset == PeriodPreset.today) ...[
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 12 * scale,
                vertical: 6 * scale,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD),
                borderRadius: BorderRadius.circular(16 * scale),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8 * scale,
                    height: 8 * scale,
                    decoration: const BoxDecoration(
                      color: Color(0xFF4CAF50),
                      shape: BoxShape.circle,
                    ),
                  ),
                  SizedBox(width: 6 * scale),
                  Text(
                    '실시간',
                    style: TextStyle(
                      fontSize: 26 * scale,
                      fontWeight: FontWeight.w500,
                      color: const Color(0xFF1976D2),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: 12 * scale),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetButton(double scale, String label, PeriodPreset preset) {
    final isSelected = _selectedPreset == preset;
    return InkWell(
      onTap: () => _selectPreset(preset),
      borderRadius: BorderRadius.circular(8 * scale),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 16 * scale,
          vertical: 10 * scale,
        ),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF3B82F6) : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(8 * scale),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 32 * scale,
            fontWeight: FontWeight.w500,
            color: isSelected ? Colors.white : Colors.black87,
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent(double scale) {
    return Column(
      children: [
        // 상단: 지표 카드 + 상세 분석
        _buildKeyMetricsRow(scale),
        SizedBox(height: 12 * scale),
        // 하단: 시간대별 생산량 + 주문 내역 + 부위별/메뉴별
        Expanded(
          child: Row(
            children: [
              // 시간대별 생산량 차트
              Expanded(
                flex: 3,
                child: _buildTrendChart(scale),
              ),
              SizedBox(width: 12 * scale),
              // 주문 내역
              Expanded(
                flex: 2,
                child: _buildOrderTimeline(scale),
              ),
              SizedBox(width: 12 * scale),
              // 부위별 + 메뉴별
              Expanded(
                flex: 2,
                child: Column(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _buildPartChart(scale),
                    ),
                    SizedBox(height: 12 * scale),
                    Expanded(
                      flex: 2,
                      child: _buildMenuList(scale),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 가동시간당 평균 생산량 (9~21시 기준, 현재까지 경과한 가동시간 평균)
  int _getOperatingHourAverageProduction() {
    if (_todayData == null || _todayData!.records.isEmpty) return 0;

    final now = DateTime.now();
    const startHour = 9;
    const endHour = 21;

    // 운영시간 내에서 "현재까지 경과한 가동시간" 계산
    final effectiveEndHour = now.hour > endHour ? endHour : now.hour;
    if (effectiveEndHour < startHour) return 0;

    final operatingHoursElapsed = effectiveEndHour - startHour + 1;
    if (operatingHoursElapsed <= 0) return 0;

    // 운영시간(9~21) 내 생산량만 집계
    final totalInOperatingHours = _todayData!.records.where((r) {
      final h = r.timestamp.hour;
      return h >= startHour && h <= endHour;
    }).length;

    return (totalInOperatingHours / operatingHoursElapsed).round();
  }

  /// 가동률 계산 (운영시간 9시~21시 기준, 생산이 있는 시간 비율)
  double _calculateOperationRate() {
    if (_todayData == null || _todayData!.records.isEmpty) return 0.0;

    final now = DateTime.now();
    final currentHour = now.hour;

    // 운영 시간: 9시~21시 (12시간)
    const startHour = 9;
    const endHour = 21;

    // 생산이 있는 시간대 수 계산
    final hourlyData = _todayData!.countByHour;
    
    // 데이터가 있는 시간대 범위 찾기
    int dataStartHour = 24;
    int dataEndHour = -1;
    for (final hour in hourlyData.keys) {
      if (hourlyData[hour]! > 0) {
        if (hour < dataStartHour) dataStartHour = hour;
        if (hour > dataEndHour) dataEndHour = hour;
      }
    }
    
    // 데이터가 없으면 0 반환
    if (dataEndHour < 0) return 0.0;
    
    // 운영 시간 범위 결정
    // 데이터가 있는 시간대와 운영 시간(9~21시)의 교집합 사용
    final effectiveStartHour = dataStartHour < startHour ? startHour : dataStartHour;
    final effectiveEndHour = dataEndHour > endHour ? endHour : dataEndHour;
    
    // 현재 시간까지의 범위로 제한
    final checkEndHour = currentHour < effectiveStartHour 
        ? effectiveEndHour 
        : (currentHour > effectiveEndHour ? effectiveEndHour : currentHour);
    
    // 운영 시간 내에서 생산이 있는 시간대 수 계산
    int activeHours = 0;
    int totalOperatingHours = 0;
    
    for (int hour = effectiveStartHour; hour <= checkEndHour; hour++) {
      if (hour >= startHour && hour <= endHour) {
        totalOperatingHours++;
        if ((hourlyData[hour] ?? 0) > 0) {
          activeHours++;
        }
      }
    }

    if (totalOperatingHours <= 0) return 0.0;
    return (activeHours / totalOperatingHours) * 100;
  }

  /// 핵심 지표 카드 행
  Widget _buildKeyMetricsRow(double scale) {
    final data = _currentPeriodData;
    final periodDays = data?.periodDays ?? 1;

    // 기간 데이터
    final totalCount = data?.totalCount ?? 0;
    final dailyAvg = data?.dailyAverage ?? 0.0;
    // 오버쿡 관련 데이터는 유지하되 카드는 숨김
    // final overcookRate = data?.overcookRate ?? 0.0;
    // final avgOvercookTime = data?.avgOvercookTime ?? 0.0;

    // 오늘 실시간 데이터
    final todayTotal = _todayData?.totalCount ?? 0;
    final operatingHourAvgProd = _getOperatingHourAverageProduction();
    final operationRate = _calculateOperationRate();
    // 오늘 에러 데이터는 유지하되 카드는 숨김
    // final todayOvercookCount = _todayData?.records.where((r) => r.hasOvercook).length ?? 0;

    // 시간당 최대 생산량 (Peak) 계산
    int maxHourlyCount = 0;
    List<int> peakHours = [];
    if (data != null) {
      final hourlyData = data.countByHour;
      if (hourlyData.isNotEmpty) {
        maxHourlyCount = hourlyData.values.reduce((a, b) => a > b ? a : b);
        // 최대 생산량과 같은 시간대들을 찾기
        peakHours = hourlyData.entries
            .where((entry) => entry.value == maxHourlyCount)
            .map((entry) => entry.key)
            .toList()
          ..sort();
      }
    }

    // Peak 시간대 문자열 생성 (예: "18~19시" 또는 "18시")
    String peakTimeStr = '';
    if (peakHours.isNotEmpty) {
      if (peakHours.length == 1) {
        peakTimeStr = '${peakHours.first}시';
      } else {
        // 연속된 시간대를 범위로 표시 (예: 18, 19 -> "18~19시")
        peakTimeStr = '${peakHours.first}~${peakHours.last}시';
      }
    }

    return Column(
      children: [
        // 첫 번째 행: 오늘 실시간 지표
        Row(
          children: [
            // 오늘 총 생산량
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: '오늘 총 생산량',
                value: '$todayTotal',
                unit: '마리',
              ),
            ),
            SizedBox(width: 12 * scale),
            // 현재 시간당 생산량
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: '가동시간당',
                value: '$operatingHourAvgProd',
                unit: '마리/시',
              ),
            ),
            SizedBox(width: 12 * scale),
            // 가동률
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: '가동률',
                value: operationRate.toStringAsFixed(0),
                unit: '%',
                valueColor: operationRate >= 80
                    ? const Color(0xFF4CAF50)
                    : operationRate >= 50
                        ? const Color(0xFFFF9800)
                        : const Color(0xFFF44336),
              ),
            ),
            // 오늘 에러 카드 숨김 (데이터는 유지)
          ],
        ),
        SizedBox(height: 12 * scale),
        // 두 번째 행: 선택된 기간 지표
        Row(
          children: [
            // 기간 총 생산량
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: periodDays == 1 ? '총 생산량' : '기간 총 생산량',
                value: '$totalCount',
                unit: '마리',
              ),
            ),
            SizedBox(width: 12 * scale),
            // 일평균 생산량
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: '일평균',
                value: dailyAvg.toStringAsFixed(1),
                unit: '마리/일',
              ),
            ),
            SizedBox(width: 12 * scale),
            // 시간당 최대 생산량 (Peak)
            Expanded(
              child: _buildMetricCard(
                scale: scale,
                title: '시간당 최대 생산량 (Peak)',
                value: maxHourlyCount > 0 ? '$maxHourlyCount' : '0',
                unit: peakTimeStr.isNotEmpty ? '마리/시\n(1시간 기준, $peakTimeStr)' : '마리/시\n(1시간 기준)',
                valueColor: maxHourlyCount > 0 ? const Color(0xFF4CAF50) : Colors.black54,
              ),
            ),
            // 오버쿡 비율, 평균 오버쿡 카드 숨김 (데이터는 유지)
          ],
        ),
      ],
    );
  }

  Widget _buildMetricCard({
    required double scale,
    required String title,
    required String value,
    required String unit,
    Color? valueColor,
  }) {
    return Container(
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 30 * scale,
              fontWeight: FontWeight.w500,
              color: Colors.black54,
            ),
          ),
          SizedBox(height: 8 * scale),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 52 * scale,
                  fontWeight: FontWeight.bold,
                  color: valueColor ?? Colors.black87,
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: 6 * scale, left: 4 * scale),
                child: Text(
                  unit,
                  style: TextStyle(
                    fontSize: 26 * scale,
                    color: Colors.black54,
                    height: 1.2, // 여러 줄 지원
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.visible,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 트렌드 차트 (기간에 따라 일별 또는 시간별)
  Widget _buildTrendChart(double scale) {
    final data = _currentPeriodData;
    final periodDays = data?.periodDays ?? 1;

    // 1일이면 시간별, 그 외는 일별 차트
    final isHourlyChart = periodDays == 1;

    return Container(
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isHourlyChart ? '시간대별 생산량' : '일별 생산량 추이',
            style: TextStyle(
              fontSize: 36 * scale,
              fontWeight: FontWeight.bold,
              color: Colors.black87,
            ),
          ),
          SizedBox(height: 16 * scale),
          Expanded(
            child: isHourlyChart
                ? _buildHourlyLineChart(scale, data)
                : _buildDailyBarChart(scale, data),
          ),
        ],
      ),
    );
  }

  Widget _buildHourlyLineChart(double scale, PeriodProductionData? data) {
    final hourlyData = data?.countByHour ?? {};

    final maxY = hourlyData.values.isEmpty ? 10.0 : (hourlyData.values.reduce((a, b) => a > b ? a : b) + 5).toDouble();

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: 23,
        minY: 0,
        maxY: maxY,
        lineTouchData: LineTouchData(
          enabled: true,
          touchTooltipData: LineTouchTooltipData(
            getTooltipColor: (spot) => const Color(0xFF1A1A1A),
            tooltipRoundedRadius: 12 * scale,
            tooltipPadding: EdgeInsets.symmetric(
              horizontal: 16 * scale,
              vertical: 12 * scale,
            ),
            getTooltipItems: (spots) {
              return spots.map((spot) {
                return LineTooltipItem(
                  '${spot.x.toInt()}시\n${spot.y.toInt()}마리',
                  TextStyle(
                    color: Colors.white,
                    fontSize: 28 * scale,
                    fontWeight: FontWeight.bold,
                    height: 1.3,
                  ),
                );
              }).toList();
            },
          ),
          handleBuiltInTouches: true,
        ),
        titlesData: FlTitlesData(
          show: true,
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 40 * scale,
              getTitlesWidget: (value, meta) {
                if (value % 3 == 0) {
                  return Padding(
                    padding: EdgeInsets.only(top: 8 * scale),
                    child: Text(
                      '${value.toInt()}시',
                      style: TextStyle(
                        fontSize: 26 * scale,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 50 * scale,
              getTitlesWidget: (value, meta) {
                return Text(
                  value.toInt().toString(),
                  style: TextStyle(
                    fontSize: 24 * scale,
                    fontWeight: FontWeight.w600,
                    color: Colors.black87,
                  ),
                );
              },
            ),
          ),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        borderData: FlBorderData(
          show: true,
          border: Border(
            bottom: BorderSide(
              color: Colors.grey.withValues(alpha: 0.3),
              width: 2 * scale,
            ),
            left: BorderSide(
              color: Colors.grey.withValues(alpha: 0.3),
              width: 2 * scale,
            ),
          ),
        ),
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: maxY / 5,
          getDrawingHorizontalLine: (value) {
            return FlLine(
              color: Colors.grey.withValues(alpha: 0.15),
              strokeWidth: 1.5 * scale,
              dashArray: [5, 5],
            );
          },
        ),
        lineBarsData: [
          LineChartBarData(
            spots: List.generate(24, (hour) {
              return FlSpot(hour.toDouble(), (hourlyData[hour] ?? 0).toDouble());
            }),
            isCurved: true,
            curveSmoothness: 0.35,
            color: const Color(0xFFE53935),
            barWidth: 4 * scale,
            dotData: FlDotData(
              show: true,
              getDotPainter: (spot, percent, barData, index) {
                return FlDotCirclePainter(
                  radius: 5 * scale,
                  color: Colors.white,
                  strokeWidth: 3 * scale,
                  strokeColor: const Color(0xFFE53935),
                );
              },
            ),
            belowBarData: BarAreaData(
              show: false, // 0 아래로 내려가는 영역 제거
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDailyBarChart(double scale, PeriodProductionData? data) {
    final dailyTotals = data?.dailyTotals ?? {};

    final sortedDates = dailyTotals.keys.toList()..sort();

    if (sortedDates.isEmpty) {
      return Center(
        child: Text(
          '데이터 없음',
          style: TextStyle(fontSize: 32 * scale, color: Colors.black38),
        ),
      );
    }

    final maxY = dailyTotals.values.isEmpty ? 10.0 : (dailyTotals.values.reduce((a, b) => a > b ? a : b) + 5).toDouble();

    return BarChart(
      BarChartData(
        maxY: maxY,
        barTouchData: BarTouchData(
          enabled: true,
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (group) => const Color(0xFF1A1A1A),
            tooltipRoundedRadius: 12 * scale,
            tooltipPadding: EdgeInsets.symmetric(
              horizontal: 16 * scale,
              vertical: 12 * scale,
            ),
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final date = sortedDates[groupIndex];
              final dateObj = DateTime.parse(date);
              return BarTooltipItem(
                '${dateObj.month}/${dateObj.day}\n${rod.toY.toInt()}마리',
                TextStyle(
                  color: Colors.white,
                  fontSize: 28 * scale,
                  fontWeight: FontWeight.bold,
                  height: 1.3,
                ),
              );
            },
          ),
          handleBuiltInTouches: true,
        ),
        titlesData: FlTitlesData(
          show: true,
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 40 * scale,
              getTitlesWidget: (value, meta) {
                final index = value.toInt();
                if (index >= 0 && index < sortedDates.length) {
                  final showEvery = sortedDates.length > 14 ? 3 : (sortedDates.length > 7 ? 2 : 1);
                  if (index % showEvery != 0) return const SizedBox.shrink();

                  final date = DateTime.parse(sortedDates[index]);
                  return Padding(
                    padding: EdgeInsets.only(top: 8 * scale),
                    child: Text(
                      '${date.month}/${date.day}',
                      style: TextStyle(
                        fontSize: 26 * scale,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 50 * scale,
              getTitlesWidget: (value, meta) {
                return Text(
                  value.toInt().toString(),
                  style: TextStyle(
                    fontSize: 24 * scale,
                    fontWeight: FontWeight.w600,
                    color: Colors.black87,
                  ),
                );
              },
            ),
          ),
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        ),
        borderData: FlBorderData(
          show: true,
          border: Border(
            bottom: BorderSide(
              color: Colors.grey.withValues(alpha: 0.3),
              width: 2 * scale,
            ),
            left: BorderSide(
              color: Colors.grey.withValues(alpha: 0.3),
              width: 2 * scale,
            ),
          ),
        ),
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: maxY / 5,
          getDrawingHorizontalLine: (value) {
            return FlLine(
              color: Colors.grey.withValues(alpha: 0.15),
              strokeWidth: 1.5 * scale,
              dashArray: [5, 5],
            );
          },
        ),
        barGroups: List.generate(sortedDates.length, (index) {
          final date = sortedDates[index];
          final value = dailyTotals[date] ?? 0;

          return BarChartGroupData(
            x: index,
            barRods: [
              BarChartRodData(
                toY: value.toDouble(),
                gradient: const LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xFFE53935),
                    Color(0xFFFF6B6B),
                  ],
                ),
                width: 24 * scale,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(8 * scale),
                ),
                backDrawRodData: BackgroundBarChartRodData(
                  show: true,
                  toY: maxY,
                  color: Colors.grey.withValues(alpha: 0.1),
                ),
              ),
            ],
            barsSpace: 8 * scale,
          );
        }),
      ),
    );
  }

  Widget _buildPartChart(double scale) {
    final records = _currentPeriodData?.records ?? [];
    
    // 부위별 총 생산량 계산
    final Map<String, int> partCounts = {};
    for (final record in records) {
      final part = record.menuName.split('+').first.trim();
      partCounts[part] = (partCounts[part] ?? 0) + 1;
    }

    if (partCounts.isEmpty) {
      return Container(
        padding: EdgeInsets.all(16 * scale),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12 * scale),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '부위별 생산량',
              style: TextStyle(
                fontSize: 36 * scale,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
            SizedBox(height: 8 * scale),
            Expanded(
              child: Center(
                child: Text(
                  '데이터 없음',
                  style: TextStyle(fontSize: 32 * scale, color: Colors.black38),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // 부위별 생산량으로 정렬
    final sortedParts = partCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // 부위별 색상
    final colors = [
      const Color(0xFFE53935),
      const Color(0xFFFF7043),
      const Color(0xFFFFB74D),
      const Color(0xFF66BB6A),
      const Color(0xFF42A5F5),
      const Color(0xFFAB47BC),
      const Color(0xFF26A69A),
      const Color(0xFFFFA726),
    ];

    // 총 생산량
    final totalCount = partCounts.values.fold(0, (sum, val) => sum + val);

    // 파이 차트 데이터 생성 (모던한 디자인)
    final pieChartSections = sortedParts.asMap().entries.map((entry) {
      final index = entry.key;
      final part = entry.value;
      final count = part.value;
      final percentage = totalCount > 0 ? (count / totalCount * 100) : 0.0;
      final color = colors[index % colors.length];

      return PieChartSectionData(
        value: count.toDouble(),
        title: percentage >= 5 ? '${percentage.toStringAsFixed(1)}%' : '', // 5% 미만은 표시 안 함
        color: color,
        radius: 120 * scale,
        titleStyle: TextStyle(
          fontSize: 30 * scale,
          fontWeight: FontWeight.bold,
          color: Colors.white,
          shadows: [
            Shadow(
              color: Colors.black.withValues(alpha: 0.3),
              blurRadius: 4,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        badgeWidget: percentage < 5
            ? Container(
                padding: EdgeInsets.all(4 * scale),
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${percentage.toStringAsFixed(1)}%',
                  style: TextStyle(
                    fontSize: 20 * scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              )
            : null,
        badgePositionPercentageOffset: 1.3,
      );
    }).toList();

    return Container(
      padding: EdgeInsets.all(24 * scale), // 패딩 증가
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * scale), // 더 둥글게
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '부위별 생산량',
            style: TextStyle(
              fontSize: 44 * scale, // 더 크게
              fontWeight: FontWeight.bold,
              color: Colors.black87,
              letterSpacing: -0.5,
            ),
          ),
          SizedBox(height: 24 * scale),
          Expanded(
            child: Row(
              children: [
                // 파이 차트
                Expanded(
                  flex: 3,
                  child: Container(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.05),
                          blurRadius: 20,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: PieChart(
                      PieChartData(
                        sections: pieChartSections,
                        sectionsSpace: 3, // 간격 증가
                        centerSpaceRadius: 50 * scale,
                        pieTouchData: PieTouchData(
                          enabled: true,
                          touchCallback: (FlTouchEvent event, pieTouchResponse) {
                            // 터치 이벤트 처리
                          },
                        ),
                        startDegreeOffset: -90, // 상단에서 시작
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 24 * scale),
                // 범례 (스크롤 가능)
                Expanded(
                  flex: 2, // 범례는 그대로
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: sortedParts.asMap().entries.map((entry) {
                        final index = entry.key;
                        final part = entry.value;
                        final count = part.value;
                        final percentage = totalCount > 0 ? (count / totalCount * 100) : 0.0;
                        final color = colors[index % colors.length];

                        return Padding(
                          padding: EdgeInsets.symmetric(vertical: 8 * scale), // 간격 증가
                          child: Row(
                            children: [
                              Container(
                                width: 20 * scale, // 더 크게
                                height: 20 * scale,
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: color.withValues(alpha: 0.3),
                                      blurRadius: 4,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(width: 12 * scale),
                              Expanded(
                                child: Text(
                                  part.key,
                                  style: TextStyle(
                                    fontSize: 36 * scale, // 더 크게
                                    fontWeight: FontWeight.w600,
                                    color: Colors.black87,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              SizedBox(width: 12 * scale),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '$count',
                                    style: TextStyle(
                                      fontSize: 36 * scale, // 더 크게
                                      fontWeight: FontWeight.bold,
                                      color: Colors.black87,
                                    ),
                                  ),
                                  Text(
                                    '${percentage.toStringAsFixed(1)}%',
                                    style: TextStyle(
                                      fontSize: 28 * scale, // 더 크게
                                      fontWeight: FontWeight.w500,
                                      color: Colors.black54,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuList(double scale) {
    final menuData = _currentPeriodData?.countByMenu ?? {};
    final sortedMenus = menuData.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Container(
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '메뉴별 생산량',
            style: TextStyle(
              fontSize: 44 * scale, // 더 크게
              fontWeight: FontWeight.bold,
              color: Colors.black87,
              letterSpacing: -0.5,
            ),
          ),
          SizedBox(height: 12 * scale),
          Expanded(
            child: sortedMenus.isEmpty
                ? Center(
                    child: Text(
                      '데이터 없음',
                      style: TextStyle(fontSize: 36 * scale, color: Colors.black38),
                    ),
                  )
                : ListView.builder(
                    itemCount: sortedMenus.length,
                    itemBuilder: (context, index) {
                      final menu = sortedMenus[index];
                      final maxCount = sortedMenus.first.value;
                      final ratio = maxCount > 0 ? menu.value / maxCount : 0.0;

                      // 순위에 따른 색상 결정
                      Color progressColor;
                      Color textColor;
                      if (index == 0) {
                        // 1위: 특별한 색 (빨간색)
                        progressColor = const Color(0xFFE53935);
                        textColor = const Color(0xFFE53935);
                      } else if (index == 1) {
                        // 2위: 특별한 색 (주황색)
                        progressColor = const Color(0xFFFF9800);
                        textColor = const Color(0xFFFF9800);
                      } else if (index == 2) {
                        // 3위: 특별한 색 (파란색)
                        progressColor = const Color(0xFF2196F3);
                        textColor = const Color(0xFF2196F3);
                      } else {
                        // 나머지: 통일된 색 (회색)
                        progressColor = const Color(0xFF9E9E9E);
                        textColor = const Color(0xFF9E9E9E);
                      }

                      return Padding(
                        padding: EdgeInsets.symmetric(vertical: 8 * scale), // 간격 증가
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    menu.key.replaceAll('+', ' '),
                                    style: TextStyle(
                                      fontSize: 36 * scale, // 더 크게
                                      fontWeight: FontWeight.w600,
                                      color: Colors.black87,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Text(
                                  '${menu.value}',
                                  style: TextStyle(
                                    fontSize: 36 * scale, // 더 크게
                                    fontWeight: FontWeight.bold,
                                    color: textColor,
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(height: 8 * scale),
                            LinearProgressIndicator(
                              value: ratio,
                              backgroundColor: Colors.grey.shade200,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                progressColor,
                              ),
                              minHeight: 8 * scale, // 더 두껍게
                              borderRadius: BorderRadius.circular(4 * scale),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// 주문 타임라인 (시간별 메뉴 주문 리스트)
  Widget _buildOrderTimeline(double scale) {
    final records = _currentPeriodData?.records ?? [];
    // 최신순 정렬
    final sorted = List<ProductionRecord>.from(records)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    // 메뉴 소스별 색상
    Color _sauceColor(String menuName) {
      final lower = menuName.toLowerCase();
      if (lower.contains('간장')) return const Color(0xFF8D6E63);
      if (lower.contains('양념')) return const Color(0xFFE53935);
      if (lower.contains('후라이드') || lower.contains('프라이드')) return const Color(0xFFFFB74D);
      if (lower.contains('파닭')) return const Color(0xFF66BB6A);
      if (lower.contains('마늘')) return const Color(0xFF7E57C2);
      if (lower.contains('크리스피')) return const Color(0xFFFF7043);
      return const Color(0xFF78909C);
    }

    return Container(
      padding: EdgeInsets.all(16 * scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '주문 내역',
                style: TextStyle(
                  fontSize: 44 * scale,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                  letterSpacing: -0.5,
                ),
              ),
              const Spacer(),
              Text(
                '${sorted.length}건',
                style: TextStyle(
                  fontSize: 30 * scale,
                  fontWeight: FontWeight.w600,
                  color: Colors.black45,
                ),
              ),
            ],
          ),
          SizedBox(height: 12 * scale),
          Expanded(
            child: sorted.isEmpty
                ? Center(
                    child: Text(
                      '데이터 없음',
                      style: TextStyle(fontSize: 36 * scale, color: Colors.black38),
                    ),
                  )
                : ListView.builder(
                    itemCount: sorted.length,
                    itemBuilder: (context, index) {
                      final record = sorted[index];
                      final time = DateFormat('HH:mm').format(record.timestamp);
                      final color = _sauceColor(record.menuName);
                      final parts = record.menuName.split('+');
                      final part = parts.first.trim();
                      final sauce = parts.length > 1 ? parts[1].trim() : '';

                      // 이전 항목과 시간대가 다르면 구분선
                      final bool showHourDivider = index > 0 &&
                          sorted[index].timestamp.hour != sorted[index - 1].timestamp.hour;

                      return Column(
                        children: [
                          if (showHourDivider)
                            Padding(
                              padding: EdgeInsets.symmetric(vertical: 8 * scale),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Divider(
                                      color: Colors.grey.withValues(alpha: 0.3),
                                      thickness: 1,
                                    ),
                                  ),
                                  Padding(
                                    padding: EdgeInsets.symmetric(horizontal: 8 * scale),
                                    child: Text(
                                      '${record.timestamp.hour}시',
                                      style: TextStyle(
                                        fontSize: 24 * scale,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.black38,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: Divider(
                                      color: Colors.grey.withValues(alpha: 0.3),
                                      thickness: 1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Padding(
                            padding: EdgeInsets.symmetric(vertical: 4 * scale),
                            child: Row(
                              children: [
                                // 시간
                                SizedBox(
                                  width: 80 * scale,
                                  child: Text(
                                    time,
                                    style: TextStyle(
                                      fontSize: 28 * scale,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.black45,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                ),
                                // 색상 점
                                Container(
                                  width: 12 * scale,
                                  height: 12 * scale,
                                  decoration: BoxDecoration(
                                    color: color,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                SizedBox(width: 10 * scale),
                                // 부위
                                Text(
                                  part,
                                  style: TextStyle(
                                    fontSize: 30 * scale,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.black87,
                                  ),
                                ),
                                if (sauce.isNotEmpty) ...[
                                  SizedBox(width: 6 * scale),
                                  Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 8 * scale,
                                      vertical: 2 * scale,
                                    ),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6 * scale),
                                    ),
                                    child: Text(
                                      sauce,
                                      style: TextStyle(
                                        fontSize: 24 * scale,
                                        fontWeight: FontWeight.w600,
                                        color: color,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
