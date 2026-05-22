import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:io' show Platform, exit;
import 'pages/home_page.dart';
import 'pages/settings_page.dart';
import 'widgets/error_recovery_dialog.dart';
import 'widgets/script_recovery_dialog.dart';
import 'models/robot_feedback_data.dart';
import 'pages/production_stats_page.dart';
import 'pages/log_data_page.dart';
import 'widgets/header_widget.dart';
import 'services/tcp_service.dart';
import 'services/sound_service.dart';
import 'services/log_service.dart';
import 'services/config_service.dart';
import 'services/bridge_service.dart';
import 'services/screen_capture_service.dart';
import 'services/auto_update_service.dart';
import 'services/production_data_service.dart';
import 'package:window_manager/window_manager.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

// 플랫폼별 타겟 해상도 정의
// Windows: 1280 x 1024
// Android: 2560 x 1600
double get targetWidth => Platform.isWindows ? 1280.0 : 2560.0;
double get targetHeight => Platform.isWindows ? 1024.0 : 1600.0;

// 1280x1024 터치 환경: 기존 설계 단위를 화면에 맞추되 버튼/폰트는 크게 유지
double get platformUIScale => Platform.isWindows ? 0.6 : 1.0;

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Windows 데스크톱: sqflite FFI 초기화 (Android는 자동)
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  // 화면 항상 켜짐 유지 (Android 잠금 방지, Windows는 무시됨)
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      await WakelockPlus.enable();
      debugPrint('✅ Wakelock 활성화: 화면 꺼짐 방지');
    } catch (e) {
      debugPrint('⚠️ Wakelock 활성화 실패: $e');
    }
  }

  await LogService.instance.initialize();
  // 앱 시작 시 메뉴/전역 설정(JSON)을 먼저 로드해서 overcookTimePercent 등의 기본값이
  // 하드코딩된 fallback(예: 10%)이 아니라 JSON 값 기준으로 동작하도록 보장
  await ConfigService.loadMenuConfig(forceReload: true);

  // Bridge 중계서버 연동 초기화
  // Windows: 같은 PC에서 테스트 → localhost
  // Android(태블릿): 실제 서버 IP
  final bridgeUrl = Platform.isWindows
      ? 'http://localhost:9000'
      : 'http://192.168.5.100:9000';
  BridgeService.instance.configure(
    bridgeUrl: bridgeUrl,
    storeId: 'K1-DT-001', // {기기}-{지역코드}-{번호} 동탄점
    enabled: true,
  );

  // 생산 데이터 초기화 (JSON 로드 + SQLite 백필)
  await ProductionDataService.instance.initialize();

  // 자동 업데이트 서비스 초기화
  final packageInfo = await PackageInfo.fromPlatform();
  AutoUpdateService.instance.configure(
    bridgeUrl: bridgeUrl,
    currentVersion: packageInfo.version,
  );

  // Windows: 고정 크기 윈도우 (마우스 이동 가능)
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();

    WindowOptions windowOptions = const WindowOptions(
      size: Size(1280, 1024),
      minimumSize: Size(1280, 1024),
      center: true,
      titleBarStyle: TitleBarStyle.hidden,
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }

  runApp(const K1App());
}

class K1App extends StatelessWidget {
  const K1App({super.key});

  @override
  Widget build(BuildContext context) {
    // 가로 모드로 고정
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);

    return MaterialApp(
      title: '튀김조리시스템 K1',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('ko', 'KR'), Locale('en', 'US')],
      locale: const Locale('ko', 'KR'),
      home: const MainScreen(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen>
    with SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  List<Widget>? _cachedPages;
  double? _cachedScale;
  bool _servicesInitialized = false;
  final GlobalKey _screenKey = GlobalKey();

  // 에러 복구 팝업 관련
  StreamSubscription<RobotFeedbackData>? _errorFeedbackSub;
  StreamSubscription<String>? _errorCommandSub;
  StreamSubscription<bool>? _scriptStatusSub;
  bool _isErrorDialogShowing = false;
  bool _wasScriptRunning = false;
  int? _latestRobotMode;
  String? _latestRobotModeText;
  DateTime? _lastRecoveryCompleted; // 복구 완료 후 3초간 재감지 방지
  bool _waitingForNormalMode = false; // 복구 미완료 닫기 시 정상 모드 대기

  // 비상정지 길게 누르기 게이지
  late AnimationController _emergencyHoldController;
  bool _emergencyHolding = false;

  List<Widget> _buildPages(double scale) {
    if (_cachedPages != null && _cachedScale == scale) {
      return _cachedPages!;
    }

    _cachedScale = scale;
    _cachedPages = [
      const HomePage(),
      SettingsPage(scale: scale),
      LogDataPage(scale: scale),
      ProductionStatsPage(scale: scale),
    ];

    return _cachedPages!;
  }

  @override
  void initState() {
    super.initState();
    _emergencyHoldController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    _emergencyHoldController.addListener(() {
      if (mounted) setState(() {});
    });
    _emergencyHoldController.addStatusListener((status) {
      if (status == AnimationStatus.completed && _emergencyHolding) {
        _emergencyHolding = false;
        _executeEmergencyStop(_cachedScale ?? 1.0);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_servicesInitialized) {
      _servicesInitialized = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final bridgeUrl = Platform.isWindows
            ? 'http://localhost:9000'
            : 'http://192.168.5.100:9000';
        ScreenCaptureService.instance.configure(
          bridgeUrl: bridgeUrl,
          boundaryKey: _screenKey,
        );
        AutoUpdateService.instance.checkForUpdate(context);
        // 에러 감지 구독 시작
        _subscribeToErrorDetection();
      });
    }
  }

  void _subscribeToErrorDetection() {
    // 로봇 피드백으로 충돌/비상정지 감지
    _errorFeedbackSub = TcpService.instance.robotFeedbackDataStream.listen((
      data,
    ) {
      _latestRobotMode = data.robotMode;
      _latestRobotModeText = data.robotModeText;
      if (!mounted || _isErrorDialogShowing) return;
      // 복구 완료 직후 3초간 무시
      if (_lastRecoveryCompleted != null &&
          DateTime.now().difference(_lastRecoveryCompleted!).inSeconds < 3) {
        return;
      }

      // 복구 없이 닫은 경우: 로봇이 정상 모드로 돌아올 때까지 재팝업 차단
      if (_waitingForNormalMode) {
        if (data.robotMode != 11 &&
            data.robotMode != 9 &&
            data.robotModeText != '충돌 감지' &&
            data.robotModeText != '에러 감지') {
          _waitingForNormalMode = false; // 정상 모드 복귀 → 다음 에러부터 감지 재개
        }
        return;
      }

      if (data.robotMode == 11 || data.robotModeText == '충돌 감지') {
        _showErrorRecoveryDialog(ErrorType.collision);
      } else if (data.robotMode == 9 || data.robotModeText == '에러 감지') {
        _showErrorRecoveryDialog(ErrorType.emergency);
      }
    });

    // 명령어 응답으로 비상정지 감지
    _errorCommandSub = TcpService.instance.commandStream.listen((response) {
      if (!mounted || _isErrorDialogShowing) return;
      if (_lastRecoveryCompleted != null &&
          DateTime.now().difference(_lastRecoveryCompleted!).inSeconds < 3) {
        return;
      }

      if (response.contains('EmergencyStop(1)')) {
        _showErrorRecoveryDialog(ErrorType.emergency);
      }
    });

    _scriptStatusSub = TcpService.instance.scriptStatusStream.listen((
      isRunning,
    ) {
      if (isRunning) {
        _wasScriptRunning = true;
        return;
      }

      final wasRunning = _wasScriptRunning;
      _wasScriptRunning = false;
      if (!wasRunning || !mounted || _isErrorDialogShowing) return;

      if (TcpService.instance.consumeManualScriptStopRequest()) return;
      if (_lastRecoveryCompleted != null &&
          DateTime.now().difference(_lastRecoveryCompleted!).inSeconds < 3) {
        return;
      }

      final isEmergency =
          _latestRobotMode == 9 || _latestRobotModeText == '에러 감지';
      final isCollision =
          _latestRobotMode == 11 || _latestRobotModeText == '충돌 감지';
      if (isEmergency || isCollision) return;

      _showScriptRecoveryDialog();
    });
  }

  void _showScriptRecoveryDialog() {
    if (_isErrorDialogShowing || !mounted) return;
    _isErrorDialogShowing = true;

    TcpService.instance.setRunningState(false);
    Navigator.of(context).popUntil((route) => route is! DialogRoute);

    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;
    final effectiveHeight = isPortrait ? screenWidth : screenHeight;
    final widthScale = effectiveWidth / targetWidth;
    final heightScale = effectiveHeight / targetHeight;
    final baseScale = widthScale < heightScale ? widthScale : heightScale;
    final scale = baseScale * platformUIScale;

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0xCC000000),
      builder: (ctx) => ScriptRecoveryDialog(scale: scale),
    ).then((recovered) {
      _isErrorDialogShowing = false;
      _lastRecoveryCompleted = DateTime.now();
      if (recovered != true) {
        _waitingForNormalMode = true;
      }
    });
  }

  void _showErrorRecoveryDialog(ErrorType type) {
    if (_isErrorDialogShowing || !mounted) return;
    _isErrorDialogShowing = true;

    // RUNNING 상태 해제
    TcpService.instance.setRunningState(false);

    // 관제센터에 이벤트 전송
    final now = DateTime.now();
    final eventType = type == ErrorType.emergency
        ? 'EMERGENCY_STOP'
        : 'COLLISION';
    BridgeService.instance.sendEvent(
      eventId: '${now.millisecondsSinceEpoch}_$eventType',
      timestamp: now.toIso8601String(),
      eventType: eventType,
    );

    // 기존에 열린 다이얼로그(초벌완료 팝업 등)가 있으면 먼저 닫기
    // Navigator에서 route가 dialog인 것들을 모두 pop
    Navigator.of(context).popUntil((route) => route is! DialogRoute);

    // 현재 scale 계산
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;
    final effectiveHeight = isPortrait ? screenWidth : screenHeight;
    final widthScale = effectiveWidth / targetWidth;
    final heightScale = effectiveHeight / targetHeight;
    final baseScale = widthScale < heightScale ? widthScale : heightScale;
    final scale = baseScale * platformUIScale;

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0xCC000000),
      builder: (ctx) => ErrorRecoveryDialog(scale: scale, errorType: type),
    ).then((recovered) {
      _isErrorDialogShowing = false;
      _lastRecoveryCompleted = DateTime.now();
      if (recovered == true) {
        // 복구 완료 닫기 → 비상정지 플래그 해제 + 명령어 추가 허용
        HomePage.instance?.clearEmergencyStop();
      } else {
        // 복구 없이 닫기 → 로봇이 정상 모드로 돌아올 때까지 재팝업 차단
        _waitingForNormalMode = true;
        HomePage.instance?.clearEmergencyStop();
      }
    });
  }

  @override
  void dispose() {
    _emergencyHoldController.dispose();
    _errorFeedbackSub?.cancel();
    _errorCommandSub?.cancel();
    _scriptStatusSub?.cancel();
    ScreenCaptureService.instance.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;

    // 가로 모드 강제: 세로가 더 길면 가로/세로를 교체
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;
    final effectiveHeight = isPortrait ? screenWidth : screenHeight;

    // 타겟 해상도 비율에 맞춰 스케일 계산
    // 실제 화면 크기를 기준으로 scale 계산
    final widthScale = effectiveWidth / targetWidth;
    final heightScale = effectiveHeight / targetHeight;
    // 더 작은 비율을 사용하여 모든 요소가 화면에 맞도록 함 (비율 유지)
    // 플랫폼별 UI 배율 적용 (Windows는 해상도가 높아 UI를 키움)
    final baseScale = widthScale < heightScale ? widthScale : heightScale;
    final scale = baseScale * platformUIScale;

    final pages = _buildPages(scale);

    // 실제 화면 크기를 그대로 사용하여 잘림 방지
    return RepaintBoundary(
      key: _screenKey,
      child: Scaffold(
        body: Column(
          children: [
            // 검은색 헤더 (모든 페이지에서 공통)
            HeaderWidget(scale: scale),
            // 페이지 콘텐츠
            Expanded(
              child: IndexedStack(index: _currentIndex, children: pages),
            ),
          ],
        ),
        bottomNavigationBar: _buildBottomNavigationBar(scale),
      ),
    );
  }

  Widget _buildBottomNavigationBar(double scale) {
    return Container(
      height: 96 * scale, // 110 * 0.87
      decoration: const BoxDecoration(color: Color(0xFFFFFFFF)),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _buildNavButton('홈', 0, scale),
          _buildNavButton('제어 설정', 1, scale),
          _buildNavButton('로그 데이터', 2, scale),
          _buildNavButton('생산 현황', 3, scale),
          // 구분선
          Container(
            width: 2 * scale,
            height: 50 * scale,
            margin: EdgeInsets.symmetric(horizontal: 4 * scale),
            decoration: BoxDecoration(
              color: const Color(0xFFCCCCCC),
              borderRadius: BorderRadius.circular(1 * scale),
            ),
          ),
          _buildActionButton('비상정지', scale, isEmergency: true),
          _buildActionButton('프로그램종료', scale, isExit: true),
        ],
      ),
    );
  }

  Widget _buildNavButton(String text, int index, double scale) {
    final isSelected = _currentIndex == index;

    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() {
            _currentIndex = index;
          });
        },
        child: Container(
          height: 78 * scale, // 90 * 0.87
          margin: EdgeInsets.symmetric(horizontal: 6.5 * scale), // 7.5 * 0.87
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFF888888)
                : const Color(0xFFE5E5E5),
            borderRadius: BorderRadius.circular(22 * scale), // 25 * 0.87
          ),
          child: Center(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 39 * scale, // 45 * 0.87
                fontWeight: FontWeight.bold,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _executeEmergencyStop(double scale) async {
    await TcpService.instance.emergencyStop();
    SoundService.instance.playEmergencyStop();
    // Bridge 중계서버에 비상정지 이벤트 전송 (자동 녹화 트리거)
    final now = DateTime.now();
    BridgeService.instance.sendEvent(
      eventId: '${now.millisecondsSinceEpoch}_EMERGENCY_STOP',
      timestamp: now.toIso8601String(),
      eventType: 'EMERGENCY_STOP',
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('비상정지 명령 전송', style: TextStyle(fontSize: 30 * scale)),
          backgroundColor: const Color(0xFFF44336),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Widget _buildActionButton(
    String text,
    double scale, {
    bool isEmergency = false,
    bool isExit = false,
  }) {
    if (isEmergency) {
      return Expanded(
        child: GestureDetector(
          onTap: () => _executeEmergencyStop(scale),
          child: Container(
            height: 78 * scale,
            margin: EdgeInsets.symmetric(horizontal: 6.5 * scale),
            decoration: BoxDecoration(
              color: const Color(0xFFB71C1C),
              borderRadius: BorderRadius.circular(22 * scale),
            ),
            child: Center(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 39 * scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFFFFFFFF),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Expanded(
      child: GestureDetector(
        onTap: isExit
            ? () async {
                // 프로그램 종료 확인 다이얼로그
                final shouldExit = await showDialog<bool>(
                  context: context,
                  barrierDismissible: false,
                  builder: (context) {
                    return Dialog(
                      backgroundColor: Colors.transparent,
                      child: Container(
                        width: 1200 * scale,
                        padding: EdgeInsets.all(80 * scale),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFFFF),
                          borderRadius: BorderRadius.circular(30 * scale),
                          border: Border.all(
                            color: const Color(0xFF000000),
                            width: 3 * scale,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(
                                0xFF000000,
                              ).withValues(alpha: 0.25),
                              blurRadius: 20 * scale,
                              spreadRadius: 5 * scale,
                              offset: Offset(0, 5 * scale),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 제목
                            Text(
                              '프로그램 종료',
                              style: TextStyle(
                                fontSize: 85 * scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF000000),
                                letterSpacing: 2 * scale,
                              ),
                            ),
                            SizedBox(height: 50 * scale),
                            // 구분선
                            Container(
                              height: 2 * scale,
                              color: const Color(0xFFE0E0E0),
                              margin: EdgeInsets.symmetric(
                                vertical: 30 * scale,
                              ),
                            ),
                            // 메시지
                            Text(
                              '프로그램을 종료하시겠습니까?',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 58 * scale,
                                fontWeight: FontWeight.w500,
                                color: const Color(0xFF333333),
                              ),
                            ),
                            SizedBox(height: 60 * scale),
                            // 버튼들
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                // 취소 버튼
                                Expanded(
                                  child: Container(
                                    height: 120 * scale,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF5F5F5),
                                      borderRadius: BorderRadius.circular(
                                        25 * scale,
                                      ),
                                      border: Border.all(
                                        color: const Color(0xFF000000),
                                        width: 2 * scale,
                                      ),
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () =>
                                            Navigator.of(context).pop(false),
                                        borderRadius: BorderRadius.circular(
                                          25 * scale,
                                        ),
                                        child: Center(
                                          child: Text(
                                            '취소',
                                            style: TextStyle(
                                              fontSize: 50 * scale,
                                              fontWeight: FontWeight.bold,
                                              color: const Color(0xFF000000),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                SizedBox(width: 30 * scale),
                                // 종료 버튼
                                Expanded(
                                  child: Container(
                                    height: 120 * scale,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF44336), // 빨간색
                                      borderRadius: BorderRadius.circular(
                                        25 * scale,
                                      ),
                                      border: Border.all(
                                        color: const Color(0xFF000000),
                                        width: 2 * scale,
                                      ),
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () =>
                                            Navigator.of(context).pop(true),
                                        borderRadius: BorderRadius.circular(
                                          25 * scale,
                                        ),
                                        child: Center(
                                          child: Text(
                                            '종료',
                                            style: TextStyle(
                                              fontSize: 50 * scale,
                                              fontWeight: FontWeight.bold,
                                              color: const Color(0xFFFFFFFF),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );

                if (shouldExit == true) {
                  // TCP 연결 종료
                  await TcpService.instance.disconnect();
                  // 프로그램 종료
                  exit(0);
                }
              }
            : null,
        child: Container(
          height: 78 * scale, // 90 * 0.87
          margin: EdgeInsets.symmetric(horizontal: 6.5 * scale), // 7.5 * 0.87
          decoration: BoxDecoration(
            color: isExit ? const Color(0xFFFF9800) : const Color(0xFFE5E5E5),
            borderRadius: BorderRadius.circular(22 * scale), // 25 * 0.87
          ),
          child: Center(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 39 * scale, // 45 * 0.87
                fontWeight: FontWeight.bold,
                color: const Color(0xFFFFFFFF),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
