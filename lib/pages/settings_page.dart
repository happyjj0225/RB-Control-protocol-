import 'dart:async';
import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:flutter/services.dart';
import '../config/menu_config.dart';
import '../config/tcp_config.dart';
import '../services/config_service.dart';
import '../services/bridge_service.dart';
import '../services/tcp_service.dart';
import '../services/sound_service.dart';
import '../services/macro_service.dart';
import '../models/robot_feedback_data.dart';
import 'home_page.dart';

class SettingsPage extends StatefulWidget {
  final double scale;

  const SettingsPage({super.key, required this.scale});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with SingleTickerProviderStateMixin {
  static const String _releaseVersionName = '1.3';
  static const String _releaseBuildName = '1.3.0+2026050401';
  static const String _releaseDate = '2026.05.04';
  static const List<String> _releaseNotes = [
    '조리바스켓 사용정지는 바스켓이 비어 있고, 대기열/pending/수행 중 명령이 모두 없을 때만 가능하도록 변경',
    '메뉴 비우기도 바스켓 busy 상태가 아니고, 대기열/pending/수행 중 명령이 모두 없을 때만 가능하도록 변경',
    '사용정지 또는 메뉴 비우기가 차단될 때 기다려야 하는 명령어 개수와 목록을 표시',
    '명령 처리 중 바스켓 상태를 수동으로 바꾸는 상황을 줄여 로봇 동작과 화면 상태 불일치 위험 완화',
    '설정 화면에서 스크립트 서버 상태를 메뉴 버튼 박스 아래로 이동',
    '메뉴 버튼 오른쪽 영역은 빈 칸으로 유지하여 상태 카드 배치를 정리',
    '메인 화면 사이드 전용 카드 폭을 475로 확대',
    '수동 조리 튀김기 카드 폭을 15 줄여 투입 영역 간격 조정',
    '사이드 전용 카드의 남은시간을 퍼센트 위 행으로 이동하고 우측 정렬',
  ];

  double _shakeTimePercent = 30.0;
  double _overcookTimePercent = 3.0;
  bool _isLoading = true;
  bool _isAdminMode = false; // 관리자 모드
  bool _isRobotMockMode = false;
  bool _isSwitchingTcpMode = false;
  static const String _adminPassword = '1991'; // 관리자 비밀번호

  // 안내음성 설정
  double _voiceVolume = 1.0; // 기본값 최대 (100%)
  String _currentScriptName = ''; // 현재 스크립트명
  // NOTE: 설정 변경 시 즉시 자동 저장하므로 별도의 "변경됨" 플래그는 사용하지 않음.
  // 자동 저장 디바운스 (값 변경이 연속으로 발생해도 저장은 한 번만)
  Timer? _autoSaveTimer;
  final TcpService _tcpService = TcpService.instance;
  late TabController _tabController;

  // 로봇 연결 상태
  bool _isRobotConnected = false;
  bool _isRobotFeedbackConnected = false;
  bool _isServerConnected = false; // 6601 서버 연결 상태
  StreamSubscription<bool>? _robotConnectionSubscription;
  StreamSubscription<bool>? _robotFeedbackConnectionSubscription;
  StreamSubscription<bool>? _serverConnectionSubscription;

  // Script 실행 상태 (로봇 모드 7=실행 중)
  int _robotModeNumber = 1; // 로봇 모드 숫자 (7=실행 모드, 5=활성화)
  bool get _isScriptRunning => _robotModeNumber == 7;
  // 로봇모드 LED 깜박임(헤더와 동일: 실행 모드일 때만)
  Timer? _robotModeBlinkTimer;
  double _robotModeBlinkOpacity = 1.0;
  // RunTime (로봇 부팅 후 경과 시간, 초 단위)
  int _runTime = 0;
  // ErrorStatus (로봇 경보 상태, 0=없음, 1=있음) - 현재 화면에서는 미사용(추후 확장용)
  // ignore: unused_field
  int _errorStatus = 0;
  // 로봇 활성화 상태 (robotMode == 5 또는 7)
  bool _isRobotEnabled = false;
  // 비상정지 상태 (robotMode == 9 또는 robotModeText == "에러 감지")
  bool _isEmergencyStop = false;
  StreamSubscription<RobotFeedbackData>? _robotFeedbackDataSubscription;
  StreamSubscription<String>? _robotModeSubscription; // 로봇 모드 구독
  // 큐 상태
  int _queueLength = 0;
  // ignore: unused_field
  StreamSubscription<int>? _queueUpdateSubscription;
  // 청소 토글 상태 (-1: 없음, 0~5: 해당 바스켓 청소 중)
  int _activeCleanBasket = -1;
  // 상태 확인 로그
  final List<String> _statusLogs = [];
  final TextEditingController _menuPartController = TextEditingController();
  final TextEditingController _menuCookController = TextEditingController();
  final TextEditingController _menuShapeController = TextEditingController();
  String _menuAddStatus = '';
  bool _menuAddBusy = false;

  // 로봇 명령어 응답 대기 (ErrorRecoveryPage와 유사한 패턴)
  Future<bool> _waitForRobotResponse(String command, Duration timeout) async {
    final completer = Completer<bool>();
    StreamSubscription<String>? subscription;
    Timer? timeoutTimer;

    final upperCommand = command.toUpperCase().trim();

    subscription = _tcpService.commandStream.listen((response) {
      final upperResponse = response.toUpperCase().trim();

      // 응답이 명령어와 관련이 있는지 또는 일반적인 성공 응답인지 확인
      if (upperResponse.contains(upperCommand) ||
          upperResponse.contains('OK') ||
          upperResponse.contains('SUCCESS') ||
          upperResponse.contains('DONE') ||
          upperResponse.contains('COMPLETE') ||
          upperResponse.contains('READY')) {
        if (!completer.isCompleted) {
          completer.complete(true);
          subscription?.cancel();
          timeoutTimer?.cancel();
        }
      }
    });

    timeoutTimer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(false);
        subscription?.cancel();
      }
    });

    return completer.future;
  }

  // RunTime 포맷팅 (초 단위를 시간 형식으로)
  String _formatRunTime(int seconds) {
    final days = seconds ~/ 86400;
    final hours = (seconds % 86400) ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;

    if (days > 0) {
      return '${days}일 ${hours}시간 ${minutes}분 ${secs}초';
    } else if (hours > 0) {
      return '${hours}시간 ${minutes}분 ${secs}초';
    } else if (minutes > 0) {
      return '${minutes}분 ${secs}초';
    } else {
      return '${secs}초';
    }
  }

  // 초기값 상수
  static const double _defaultShakeTimePercent = 30.0;
  static const double _defaultOvercookTimePercent = 3.0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 6, vsync: this);
    _loadSettings();
    _initializeRobotConnectionStatus();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _robotConnectionSubscription?.cancel();
    _robotFeedbackConnectionSubscription?.cancel();
    _serverConnectionSubscription?.cancel();
    _robotFeedbackDataSubscription?.cancel();
    _robotModeSubscription?.cancel();
    _robotModeBlinkTimer?.cancel();
    _autoSaveTimer?.cancel();
    _menuPartController.dispose();
    _menuCookController.dispose();
    _menuShapeController.dispose();
    super.dispose();
  }

  void _updateRobotModeBlinking() {
    if (_isScriptRunning) {
      if (_robotModeBlinkTimer == null) {
        _robotModeBlinkOpacity = 1.0;
        _robotModeBlinkTimer = Timer.periodic(
          const Duration(milliseconds: 800),
          (timer) {
            if (!mounted) return;
            setState(() {
              _robotModeBlinkOpacity = _robotModeBlinkOpacity > 0.75
                  ? 0.5
                  : 1.0;
            });
          },
        );
      }
    } else {
      _robotModeBlinkOpacity = 1.0;
      _robotModeBlinkTimer?.cancel();
      _robotModeBlinkTimer = null;
    }
  }

  void _initializeRobotConnectionStatus() {
    // 초기 상태 설정
    _isRobotConnected = _tcpService.isRobotConnected;
    _isRobotFeedbackConnected = _tcpService.isRobotFeedbackConnected;
    _isServerConnected = _tcpService.isServerConnected;
    _queueLength = _tcpService.queueLength;

    // 로봇 연결 상태 스트림 구독
    _robotConnectionSubscription = _tcpService.robotConnectionStream.listen((
      connected,
    ) {
      setState(() {
        _isRobotConnected = connected;
      });
    });

    // 로봇 피드백 연결 상태 스트림 구독
    _robotFeedbackConnectionSubscription = _tcpService
        .robotFeedbackConnectionStream
        .listen((connected) {
          setState(() {
            _isRobotFeedbackConnected = connected;
          });
        });

    // 6601 서버 연결 상태 스트림 구독
    _serverConnectionSubscription = _tcpService.serverConnectionStream.listen((
      connected,
    ) {
      setState(() {
        _isServerConnected = connected;
      });
    });

    // 로봇 모드 구독 (명령어 응답에서 RobotMode/EnableRobot/DisableRobot 파싱)
    _robotModeSubscription = _tcpService.commandStream.listen((message) {
      final wasScriptRunning = _isScriptRunning;
      // RobotMode() 응답 파싱: "0,{7},RobotMode();"
      final robotModeMatch = RegExp(
        r'\{(\d+)\},RobotMode\(\)',
      ).firstMatch(message);
      if (robotModeMatch != null) {
        final modeNumber = int.tryParse(robotModeMatch.group(1) ?? '');
        if (modeNumber != null && modeNumber >= 1 && modeNumber <= 11) {
          if (mounted) {
            setState(() {
              _robotModeNumber = modeNumber;
              _isRobotEnabled = (modeNumber == 5 || modeNumber == 7);
            });
            if (wasScriptRunning != _isScriptRunning) {
              _updateRobotModeBlinking();
            }
          }
        }
      }
      // EnableRobot/DisableRobot 응답 파싱
      final upperMsg = message.toUpperCase();
      if (upperMsg.contains('ENABLEROBOT')) {
        if (mounted) {
          setState(() {
            _isRobotEnabled = true;
          });
        }
      } else if (upperMsg.contains('DISABLEROBOT')) {
        if (mounted) {
          setState(() {
            _isRobotEnabled = false;
          });
        }
      }
    });

    // 큐 업데이트 스트림 구독
    _queueUpdateSubscription = _tcpService.queueUpdateStream.listen((
      queueLength,
    ) {
      if (mounted) {
        setState(() {
          _queueLength = queueLength;
        });
      }
    });

    // RunTime, ErrorStatus, RobotMode 구독 (로봇 피드백 데이터)
    _robotFeedbackDataSubscription = _tcpService.robotFeedbackDataStream.listen(
      (feedbackData) {
        final wasScriptRunning = _isScriptRunning;
        final newRunTime = feedbackData.runTime;
        final newErrorStatus = feedbackData.errorStatus;
        final newRobotMode = feedbackData.robotMode;
        final newRobotModeText = feedbackData.robotModeText;
        final isValidMode = newRobotMode >= 1 && newRobotMode <= 11;
        // runTime 유효성 검사 (1년 = 31536000초 이내만 허용)
        final isValidRunTime = newRunTime >= 0 && newRunTime < 31536000;

        // 유효하지 않은 로봇 모드면 활성화 상태 업데이트 스킵
        if (!isValidMode) {
          if (mounted && isValidRunTime) {
            setState(() {
              _runTime = newRunTime;
              _errorStatus = newErrorStatus;
            });
          }
          return;
        }

        // 비상정지 상태 감지 (robotMode == 9 또는 robotModeText == "에러 감지")
        final newIsEmergencyStop =
            newRobotMode == 9 || newRobotModeText == "에러 감지";

        // 비상정지가 새로 감지되면 IS_RUNNING을 FALSE로 설정
        if (newIsEmergencyStop && !_isEmergencyStop) {
          _tcpService.setRunningState(false);
          debugPrint('🚨 비상정지 감지! IS_RUNNING 상태를 FALSE로 설정');
        }

        if (mounted) {
          setState(() {
            if (isValidRunTime) _runTime = newRunTime;
            _errorStatus = newErrorStatus;
            _isEmergencyStop = newIsEmergencyStop;
            _isRobotEnabled = newRobotMode == 5 || newRobotMode == 7;
            _robotModeNumber = newRobotMode;
          });
          if (wasScriptRunning != _isScriptRunning) {
            _updateRobotModeBlinking();
          }
        }
      },
    );
  }

  Future<void> _loadSettings() async {
    setState(() {
      _isLoading = true;
    });

    try {
      // 메뉴 설정을 먼저 로드하여 전역 설정 초기화
      await ConfigService.loadMenuConfig();

      // 현재 설정값 로드
      _shakeTimePercent = ConfigService.getGlobalShakeTimePercent();
      _overcookTimePercent = ConfigService.getGlobalOvercookTimePercent();
      _isRobotMockMode = await ConfigService.loadRobotMockMode();

      // 안내음성 볼륨 동기화
      await SoundService.instance.loadSettings();
      _voiceVolume = SoundService.instance.voiceVolume;

      // 현재 스크립트명 로드
      final directConfig = await ConfigService.loadDirectCommandConfig();
      final scriptRun = directConfig['SCRIPT']?['run'] ?? '';
      final match = RegExp(r'RunScript\((.+?)\)').firstMatch(scriptRun);
      _currentScriptName = match?.group(1) ?? scriptRun;
    } catch (e) {
      debugPrint('설정 로드 실패: $e');
      // 로드 실패 시 기본값 사용
      _shakeTimePercent = _defaultShakeTimePercent;
      _overcookTimePercent = _defaultOvercookTimePercent;
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  // ignore: unused_element
  void _resetToDefaults() {
    setState(() {
      _shakeTimePercent = _defaultShakeTimePercent;
      _overcookTimePercent = _defaultOvercookTimePercent;
      ConfigService.setGlobalShakeTimePercent(_defaultShakeTimePercent);
      ConfigService.setGlobalOvercookTimePercent(_defaultOvercookTimePercent);
    });
    _scheduleAutoSave();
  }

  void _scheduleAutoSave({Duration delay = const Duration(milliseconds: 400)}) {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(delay, () {
      if (!mounted) return;
      _saveSettings();
    });
  }

  Future<void> _saveSettings() async {
    try {
      // Settings are now managed centrally by bridge server.
      // K1 only saves local-only settings (voice volume, operating mode).

      setState(() {
        // 자동 저장 완료
      });
    } catch (e) {
      debugPrint('설정 저장 실패: $e');
    }
  }

  Future<void> _switchRobotMockMode(bool enabled) async {
    if (_isSwitchingTcpMode) return;

    if (enabled && !_isRobotMockMode) {
      final authenticated = await _showDeveloperPasswordDialog();
      if (!authenticated) return;
    }

    setState(() {
      _isSwitchingTcpMode = true;
      _isRobotMockMode = enabled;
    });

    try {
      await _tcpService.disconnectServer();
      await _tcpService.disconnectFeedback();
      await _tcpService.disconnectCommandOnly();
      await ConfigService.setRobotMockMode(enabled);
      TcpConfig.clearCache();

      if (!mounted) return;
      _showModeChangeMessage(
        enabled
            ? '개발자 모드: 로컬 모의기(127.0.0.1)로 전환됨'
            : '실로봇 모드: tcp_config.json 설정으로 전환됨',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isRobotMockMode = !enabled;
      });
      await _showInfoDialog('전환 실패', '$e');
    } finally {
      if (mounted) {
        setState(() {
          _isSwitchingTcpMode = false;
        });
      }
    }
  }

  void _showModeChangeMessage(String message) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 2),
          ),
        );
    });
  }

  Future<bool> _showDeveloperPasswordDialog() async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final scale = widget.scale;
        String input = '';
        const accentColor = Color(0xFF2563EB);

        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Widget buildKey(String label, {VoidCallback? onTap, Color? color}) {
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.all(6 * scale),
                  child: SizedBox(
                    height: 92 * scale,
                    child: Material(
                      color: color ?? const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(14 * scale),
                      child: InkWell(
                        onTap: onTap,
                        borderRadius: BorderRadius.circular(14 * scale),
                        child: Center(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 40 * scale,
                              fontWeight: FontWeight.bold,
                              color: label == '확인'
                                  ? Colors.white
                                  : const Color(0xFF334155),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }

            void press(String digit) {
              if (input.length >= 4) return;
              setDialogState(() {
                input += digit;
              });
            }

            void backspace() {
              if (input.isEmpty) return;
              setDialogState(() {
                input = input.substring(0, input.length - 1);
              });
            }

            void submit() {
              Navigator.of(ctx).pop(input == _adminPassword);
            }

            return Dialog(
              backgroundColor: Colors.transparent,
              child: Container(
                width: 620 * scale,
                padding: EdgeInsets.all(32 * scale),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24 * scale),
                  border: Border.all(color: accentColor, width: 2 * scale),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '개발자 모드 인증',
                      style: TextStyle(
                        fontSize: 42 * scale,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF111827),
                      ),
                    ),
                    SizedBox(height: 18 * scale),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(4, (index) {
                        final filled = index < input.length;
                        return Container(
                          width: 28 * scale,
                          height: 28 * scale,
                          margin: EdgeInsets.symmetric(horizontal: 10 * scale),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: filled ? accentColor : Colors.transparent,
                            border: Border.all(color: accentColor, width: 2),
                          ),
                        );
                      }),
                    ),
                    SizedBox(height: 22 * scale),
                    Row(
                      children: [
                        buildKey('1', onTap: () => press('1')),
                        buildKey('2', onTap: () => press('2')),
                        buildKey('3', onTap: () => press('3')),
                      ],
                    ),
                    Row(
                      children: [
                        buildKey('4', onTap: () => press('4')),
                        buildKey('5', onTap: () => press('5')),
                        buildKey('6', onTap: () => press('6')),
                      ],
                    ),
                    Row(
                      children: [
                        buildKey('7', onTap: () => press('7')),
                        buildKey('8', onTap: () => press('8')),
                        buildKey('9', onTap: () => press('9')),
                      ],
                    ),
                    Row(
                      children: [
                        buildKey(
                          '취소',
                          onTap: () => Navigator.of(ctx).pop(false),
                        ),
                        buildKey('0', onTap: () => press('0')),
                        buildKey('⌫', onTap: backspace),
                      ],
                    ),
                    Row(
                      children: [
                        buildKey(
                          '확인',
                          onTap: submit,
                          color: input.length == 4
                              ? accentColor
                              : const Color(0xFF94A3B8),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    if (result == false && mounted) {
      _showModeChangeMessage('비밀번호가 틀렸습니다');
    }

    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: Padding(
        padding: EdgeInsets.all(40 * widget.scale),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 탭바
            TabBar(
              controller: _tabController,
              isScrollable: true,
              labelColor: const Color(0xFF2196F3),
              unselectedLabelColor: const Color(0xFF757575),
              labelStyle: TextStyle(
                fontSize: 35 * widget.scale,
                fontWeight: FontWeight.bold,
              ),
              unselectedLabelStyle: TextStyle(
                fontSize: 35 * widget.scale,
                fontWeight: FontWeight.normal,
              ),
              indicator: UnderlineTabIndicator(
                borderSide: BorderSide(
                  color: const Color(0xFF2196F3),
                  width: 3 * widget.scale,
                ),
                borderRadius: BorderRadius.circular(2),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              tabs: [
                Tab(height: 64 * widget.scale, text: '연결상태'),
                Tab(height: 64 * widget.scale, text: '로봇 제어'),
                Tab(height: 64 * widget.scale, text: '수동 복구'),
                Tab(height: 64 * widget.scale, text: '메뉴 설정'),
                Tab(height: 64 * widget.scale, text: '메뉴 추가'),
                Tab(height: 64 * widget.scale, text: '업데이트'),
              ],
            ),

            SizedBox(height: 20 * widget.scale),

            // 탭뷰
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  // 첫 번째 탭: 연결상태 (2열 레이아웃)
                  SingleChildScrollView(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 20 * widget.scale,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 왼쪽 열: 연결 상태
                          Expanded(flex: 6, child: _buildRobotConnectionCard()),
                          SizedBox(width: 20 * widget.scale),
                          // 오른쪽 열: 시스템 설정 내용 (통합 박스)
                          Expanded(flex: 4, child: _buildSystemSettingsCard()),
                        ],
                      ),
                    ),
                  ),
                  // 두 번째 탭: 로봇 제어 (로봇 제어 / 로봇 상태 확인 2열 레이아웃)
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: 20 * widget.scale,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 왼쪽: 로봇 제어 박스
                        Expanded(child: _buildRobotControlCard()),
                        SizedBox(width: 20 * widget.scale),
                        // 오른쪽: 로봇 상태 확인 박스
                        Expanded(child: _buildRobotStatusCard()),
                      ],
                    ),
                  ),
                  // 세 번째 탭: 수동 복구
                  _buildManualRecoveryTab(),
                  // 네 번째 탭: 메뉴 설정 뷰어
                  _buildMenuConfigTab(),
                  // 다섯 번째 탭: 메뉴 추가
                  _buildMenuAddTab(),
                  // 여섯 번째 탭: 업데이트 공지
                  _buildUpdateNoticeTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 수동 복구 탭
  String _recoveryStatus = '';
  bool _recoveryBusy = false;
  final Set<String> _recoveryCompleted = {}; // 완료된 스텝 번호

  Widget _buildUpdateNoticeTab() {
    final scale = widget.scale;

    return SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 20 * scale),
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.all(32 * scale),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16 * scale),
            border: Border.all(color: const Color(0xFFE2E8F0), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 12 * scale,
                offset: Offset(0, 4 * scale),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 64 * scale,
                    height: 64 * scale,
                    decoration: BoxDecoration(
                      color: const Color(0xFF2196F3).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12 * scale),
                    ),
                    child: Icon(
                      Icons.campaign,
                      color: const Color(0xFF2196F3),
                      size: 36 * scale,
                    ),
                  ),
                  SizedBox(width: 18 * scale),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '업데이트 공지',
                        style: TextStyle(
                          fontSize: 34 * scale,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF0F172A),
                        ),
                      ),
                      SizedBox(height: 4 * scale),
                      Text(
                        'v$_releaseVersionName ($_releaseDate)',
                        style: TextStyle(
                          fontSize: 22 * scale,
                          color: const Color(0xFF64748B),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              SizedBox(height: 28 * scale),
              Container(
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: 22 * scale,
                  vertical: 16 * scale,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10 * scale),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Text(
                  '버전명: $_releaseVersionName   빌드: $_releaseBuildName',
                  style: TextStyle(
                    fontSize: 22 * scale,
                    fontWeight: FontWeight.w700,
                    color: const Color(0xFF334155),
                  ),
                ),
              ),
              SizedBox(height: 28 * scale),
              Text(
                '변경 사항',
                style: TextStyle(
                  fontSize: 28 * scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF111827),
                ),
              ),
              SizedBox(height: 14 * scale),
              ..._releaseNotes.map(
                (note) => Padding(
                  padding: EdgeInsets.only(bottom: 14 * scale),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.check_circle,
                        color: const Color(0xFF22C55E),
                        size: 24 * scale,
                      ),
                      SizedBox(width: 10 * scale),
                      Expanded(
                        child: Text(
                          note,
                          style: TextStyle(
                            fontSize: 23 * scale,
                            height: 1.35,
                            color: const Color(0xFF1F2937),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildManualRecoveryTab() {
    final s = widget.scale;
    final tcp = _tcpService;

    // 스텝 데이터
    final steps = <Map<String, dynamic>>[
      {
        'num': '1',
        'label': '비상정지 해제',
        'icon': Icons.emergency,
        'color': const Color(0xFFEF4444),
        'action': () async {
          await tcp.emergencyRelease();
          await Future.delayed(const Duration(seconds: 1));
        },
      },
      {
        'num': '2',
        'label': '클리어 + 활성화',
        'icon': Icons.refresh,
        'color': const Color(0xFF3B82F6),
        'action': () async {
          if (!tcp.isRobotFeedbackConnected) await tcp.connectToFeedback();
          final tempConn = await tcp.connectToRobot();
          if (tempConn) {
            await tcp.closeDashboard();
            await Future.delayed(const Duration(milliseconds: 500));
          }
          await tcp.disconnectCommandOnly();
          await Future.delayed(const Duration(seconds: 2));
          bool connected = false;
          for (int i = 0; i < 3 && !connected; i++) {
            connected = await tcp.connectToRobot();
            if (!connected) await Future.delayed(const Duration(seconds: 2));
          }
          if (connected) {
            await Future.delayed(const Duration(seconds: 1));
            await tcp.clearError();
            await Future.delayed(const Duration(seconds: 2));
            await tcp.enableRobot();
            await Future.delayed(const Duration(seconds: 1));
          }
        },
      },
      {
        'num': '3',
        'label': '스크립트 정지',
        'icon': Icons.stop_circle_outlined,
        'color': const Color(0xFFEF4444),
        'action': () async {
          setState(() => _recoveryStatus = '스크립트 정지 중...');
          await tcp.stopScript(suppressRecoveryDialog: true);
          await Future.delayed(const Duration(milliseconds: 500));
        },
      },
      {
        'num': '4',
        'label': '그리퍼 열기',
        'icon': Icons.pan_tool_alt,
        'color': const Color(0xFFA855F7),
        'action': () async {
          for (int i = 5; i > 0; i--) {
            if (!mounted) return;
            setState(() => _recoveryStatus = '$i초 후 그리퍼가 열립니다...');
            await Future.delayed(const Duration(seconds: 1));
          }
          if (!mounted) return;
          setState(() => _recoveryStatus = '그리퍼 열기 중...');
          await tcp.controlGripper('open_1');
          await Future.delayed(const Duration(milliseconds: 500));
        },
      },
      {
        'num': '5',
        'label': '바스켓 확인',
        'icon': Icons.inventory_2_outlined,
        'color': const Color(0xFFF59E0B),
        'action': () async {
          tcp.resetBasket1Unavailable();
        },
      },
      {
        'num': '6',
        'label': '교시 시작',
        'icon': Icons.open_with,
        'color': const Color(0xFF8B5CF6),
        'action': () async {
          await tcp.startDirectTeach();
        },
      },
      {
        'num': '7',
        'label': '교시 완료',
        'icon': Icons.done,
        'color': const Color(0xFF10B981),
        'action': () async {
          await tcp.stopDirectTeach();
        },
      },
      {
        'num': '8',
        'label': '스크립트 실행',
        'icon': Icons.play_circle_outline,
        'color': const Color(0xFF06B6D4),
        'action': () async {
          await tcp.runScript();
          await Future.delayed(const Duration(seconds: 1));
          // 완료 트레이 상태를 로봇에 전송 (스크립트 실행 후 로봇 초기화되므로)
          final homePageState = HomePage.instance;
          debugPrint(
            '[설정] 완료트레이 INIT 전송 시도: homePageState=${homePageState != null ? "OK" : "NULL"}',
          );
          homePageState?.sendTrayStatusToRobot();
        },
      },
    ];

    final motionEndReceived = tcp.lastCommandMotionEndReceived;
    final hasPendingCmd =
        tcp.lastWorkCommandBeforeCollision != null ||
        tcp.reexecutionCommand != null;

    // 케이스별 추천: 중단된 명령 있으면 재수행 추천, 없으면 다음 명령 수행 추천
    final recommendReexecute = hasPendingCmd && !motionEndReceived;
    final recommendNext = !hasPendingCmd || motionEndReceived;

    final commandSteps = <Map<String, dynamic>>[
      {
        'label': motionEndReceived ? '완료 확인 (다음 진행)' : '중단된 명령 재수행',
        'icon': motionEndReceived ? Icons.check_circle_outline : Icons.replay,
        'color': hasPendingCmd
            ? (motionEndReceived
                  ? const Color(0xFF22C55E)
                  : const Color(0xFFFF5722))
            : const Color(0xFF9E9E9E),
        'enabled': hasPendingCmd,
        'recommended': recommendReexecute,
        'action': () async {
          tcp.setRunningState(false);
          await tcp.reexecutePendingCommand();
          tcp.clearCollisionState();
        },
      },
      {
        'label': '다음 명령 수행',
        'icon': Icons.skip_next,
        'color': const Color(0xFF22C55E),
        'enabled': true,
        'recommended': recommendNext,
        'action': () async {
          tcp.setRunningState(false);
          tcp.clearCollisionState(clearReexecution: true);
          tcp.processQueue();
        },
      },
    ];

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 20 * s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Spacer(),
          // 상태 표시 바
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: double.infinity,
            padding: EdgeInsets.symmetric(horizontal: 20 * s, vertical: 14 * s),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: _recoveryBusy
                    ? [const Color(0xFFFFF7ED), const Color(0xFFFFFBEB)]
                    : _recoveryStatus.contains('실패')
                    ? [const Color(0xFFFEF2F2), const Color(0xFFFFF1F2)]
                    : _recoveryStatus.isNotEmpty
                    ? [const Color(0xFFF0FDF4), const Color(0xFFF0FDFA)]
                    : [const Color(0xFFF8FAFC), const Color(0xFFF1F5F9)],
              ),
              borderRadius: BorderRadius.circular(14 * s),
              border: Border.all(
                color: _recoveryBusy
                    ? const Color(0xFFFBBF24).withValues(alpha: 0.5)
                    : _recoveryStatus.contains('실패')
                    ? const Color(0xFFEF4444).withValues(alpha: 0.3)
                    : _recoveryStatus.isNotEmpty
                    ? const Color(0xFF22C55E).withValues(alpha: 0.3)
                    : const Color(0xFFE2E8F0),
                width: 1.5,
              ),
            ),
            child: Row(
              children: [
                if (_recoveryBusy)
                  SizedBox(
                    width: 22 * s,
                    height: 22 * s,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5 * s,
                      color: const Color(0xFFF59E0B),
                    ),
                  )
                else
                  Icon(
                    _recoveryStatus.isEmpty
                        ? Icons.info_outline
                        : _recoveryStatus.contains('실패')
                        ? Icons.error_outline
                        : Icons.check_circle_outline,
                    color: _recoveryStatus.isEmpty
                        ? const Color(0xFF94A3B8)
                        : _recoveryStatus.contains('실패')
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF22C55E),
                    size: 24 * s,
                  ),
                SizedBox(width: 12 * s),
                Expanded(
                  child: Text(
                    _recoveryStatus.isEmpty
                        ? '버튼을 순서대로 눌러 복구를 진행하세요'
                        : '$_recoveryStatus  (${_recoveryCompleted.length}/8)',
                    style: TextStyle(
                      fontSize: 26 * s,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF334155),
                    ),
                  ),
                ),
              ],
            ),
          ),

          SizedBox(height: 20 * s),

          // 비상정지 복구 프로세스 가로 일자
          Text(
            '비상정지 복구',
            style: TextStyle(
              fontSize: 24 * s,
              fontWeight: FontWeight.w700,
              color: const Color(0xFFEF4444),
            ),
          ),
          SizedBox(height: 8 * s),
          Row(
            children: [
              for (int i = 0; i < steps.length; i++) ...[
                Expanded(
                  child: _buildRecoveryStepCard(
                    s,
                    steps[i],
                    i < steps.length - 1,
                  ),
                ),
                if (i < steps.length - 1)
                  Padding(
                    padding: EdgeInsets.only(bottom: 20 * s),
                    child: Icon(
                      Icons.chevron_right,
                      color: _recoveryCompleted.contains(steps[i]['num'])
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFCBD5E1),
                      size: 24 * s,
                    ),
                  ),
              ],
            ],
          ),

          SizedBox(height: 16 * s),

          // 충돌 복구 프로세스 가로 일자 (비상정지 해제 제외, 2~8단계)
          Text(
            '충돌 복구',
            style: TextStyle(
              fontSize: 24 * s,
              fontWeight: FontWeight.w700,
              color: const Color(0xFFF59E0B),
            ),
          ),
          SizedBox(height: 8 * s),
          Row(
            children: [
              for (int i = 1; i < steps.length; i++) ...[
                Expanded(
                  child: _buildRecoveryStepCard(
                    s,
                    steps[i],
                    i < steps.length - 1,
                  ),
                ),
                if (i < steps.length - 1)
                  Padding(
                    padding: EdgeInsets.only(bottom: 20 * s),
                    child: Icon(
                      Icons.chevron_right,
                      color: _recoveryCompleted.contains(steps[i]['num'])
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFCBD5E1),
                      size: 24 * s,
                    ),
                  ),
              ],
            ],
          ),

          SizedBox(height: 24 * s),

          // 구분선 + 명령 진행 섹션
          Row(
            children: [
              Expanded(
                child: Container(height: 1, color: const Color(0xFFE2E8F0)),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 16 * s),
                child: Text(
                  '명령 진행',
                  style: TextStyle(
                    fontSize: 24 * s,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF94A3B8),
                    letterSpacing: 1,
                  ),
                ),
              ),
              Expanded(
                child: Container(height: 1, color: const Color(0xFFE2E8F0)),
              ),
            ],
          ),

          SizedBox(height: 12 * s),

          // 중단된 명령 표시
          Builder(
            builder: (context) {
              final pendingCmd =
                  tcp.lastWorkCommandBeforeCollision ?? tcp.reexecutionCommand;
              final readableCmd = tcp.basketManipulationInfo;
              final hasPending = pendingCmd != null && pendingCmd.isNotEmpty;

              return Container(
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: 24 * s,
                  vertical: 18 * s,
                ),
                decoration: BoxDecoration(
                  color: hasPending
                      ? const Color(0xFFFFF7ED)
                      : const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(12 * s),
                  border: Border.all(
                    color: hasPending
                        ? const Color(0xFFE65100).withValues(alpha: 0.4)
                        : const Color(0xFF22C55E).withValues(alpha: 0.3),
                    width: hasPending ? 2 : 1,
                  ),
                ),
                child: hasPending
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                color: const Color(0xFFE65100),
                                size: 30 * s,
                              ),
                              SizedBox(width: 10 * s),
                              Text(
                                '중단된 명령',
                                style: TextStyle(
                                  fontSize: 28 * s,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFFE65100),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: 10 * s),
                          Center(
                            child: Text(
                              readableCmd ?? pendingCmd!,
                              style: TextStyle(
                                fontSize: 44 * s,
                                fontWeight: FontWeight.w800,
                                color: const Color(0xFFE65100),
                              ),
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            color: const Color(0xFF22C55E),
                            size: 28 * s,
                          ),
                          SizedBox(width: 10 * s),
                          Text(
                            '중단된 명령 없음',
                            style: TextStyle(
                              fontSize: 30 * s,
                              fontWeight: FontWeight.w700,
                              color: const Color(0xFF15803D),
                            ),
                          ),
                        ],
                      ),
              );
            },
          ),

          SizedBox(height: 12 * s),

          // 명령 진행 버튼들
          Row(
            children: [
              for (int i = 0; i < commandSteps.length; i++) ...[
                Expanded(child: _buildCommandCard(s, commandSteps[i])),
                if (i < commandSteps.length - 1) SizedBox(width: 12 * s),
              ],
            ],
          ),
          const Spacer(),
          // 프로세스 초기화 버튼 (맨 아래)
          if (_recoveryCompleted.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: 10 * s),
              child: Center(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () {
                      setState(() {
                        _recoveryCompleted.clear();
                        _recoveryStatus = '';
                      });
                    },
                    borderRadius: BorderRadius.circular(12 * s),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 30 * s,
                        vertical: 12 * s,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12 * s),
                        border: Border.all(
                          color: const Color(0xFFEF4444).withValues(alpha: 0.3),
                        ),
                      ),
                      child: Text(
                        '프로세스 초기화',
                        style: TextStyle(
                          fontSize: 26 * s,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFFEF4444),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPendingCommandInfo(double s) {
    final tcp = _tcpService;
    final pendingCmd =
        tcp.lastWorkCommandBeforeCollision ?? tcp.reexecutionCommand;
    final isRunning = tcp.isRunning;
    final queueLen = tcp.queueLength;
    final readableCmd = tcp.basketManipulationInfo;
    final nextCmd = tcp.nextQueueCommandInfo;

    final hasPending = pendingCmd != null && pendingCmd.isNotEmpty;

    if (!hasPending && !isRunning && queueLen == 0) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 20 * s, vertical: 12 * s),
      decoration: BoxDecoration(
        color: hasPending ? const Color(0xFFFFF7ED) : const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(
          color: hasPending
              ? const Color(0xFFFBBF24).withValues(alpha: 0.5)
              : const Color(0xFF22C55E).withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            hasPending
                ? Icons.warning_amber_rounded
                : Icons.check_circle_outline,
            color: hasPending
                ? const Color(0xFFF59E0B)
                : const Color(0xFF22C55E),
            size: 28 * s,
          ),
          SizedBox(width: 12 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasPending ? '중단된 명령 있음' : '중단된 명령 없음',
                  style: TextStyle(
                    fontSize: 24 * s,
                    fontWeight: FontWeight.w700,
                    color: hasPending
                        ? const Color(0xFFB45309)
                        : const Color(0xFF15803D),
                  ),
                ),
                if (hasPending && readableCmd != null)
                  Text(
                    readableCmd,
                    style: TextStyle(
                      fontSize: 20 * s,
                      color: const Color(0xFF92400E),
                    ),
                  ),
              ],
            ),
          ),
          // RUNNING 상태 + 큐 길이
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10 * s,
                    height: 10 * s,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isRunning
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF94A3B8),
                    ),
                  ),
                  SizedBox(width: 6 * s),
                  Text(
                    isRunning ? 'RUNNING' : 'IDLE',
                    style: TextStyle(
                      fontSize: 20 * s,
                      fontWeight: FontWeight.w600,
                      color: isRunning
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF94A3B8),
                    ),
                  ),
                  if (_tcpService.isProcessingQueue) ...[
                    SizedBox(width: 6 * s),
                    Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 6 * s,
                        vertical: 2 * s,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE74C3C).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4 * s),
                      ),
                      child: Text(
                        '처리중',
                        style: TextStyle(
                          fontSize: 16 * s,
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFFE74C3C),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              SizedBox(height: 4 * s),
              Text(
                '큐: ${queueLen}개${nextCmd != null ? ' (다음: $nextCmd)' : ''}',
                style: TextStyle(
                  fontSize: 18 * s,
                  color: const Color(0xFF94A3B8),
                ),
              ),
              if (tcp.pendingCommandCount > 0)
                Text(
                  'pending: ${tcp.pendingCommandList.join(", ")}',
                  style: TextStyle(
                    fontSize: 16 * s,
                    color: const Color(0xFFF59E0B),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRecoveryStepCard(
    double s,
    Map<String, dynamic> step,
    bool hasNext,
  ) {
    final color = step['color'] as Color;
    final icon = step['icon'] as IconData;
    final label = step['label'] as String;
    final num = step['num'] as String;
    final action = step['action'] as Future<void> Function();
    final isDone = _recoveryCompleted.contains(num);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 2 * s),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _recoveryBusy
              ? null
              : () async {
                  final cleanLabel = label.replaceAll('\n', ' ');
                  setState(() {
                    _recoveryBusy = true;
                    _recoveryStatus = '$cleanLabel 실행 중...';
                  });
                  try {
                    await action();
                    if (mounted)
                      setState(() {
                        _recoveryStatus = '$cleanLabel 완료';
                        _recoveryCompleted.add(num);
                      });
                  } catch (e) {
                    if (mounted)
                      setState(() => _recoveryStatus = '$cleanLabel 실패');
                  } finally {
                    if (mounted) setState(() => _recoveryBusy = false);
                  }
                },
          onLongPress: isDone
              ? () {
                  // 길게 눌러서 완료 상태 해제
                  setState(() => _recoveryCompleted.remove(num));
                }
              : null,
          borderRadius: BorderRadius.circular(16 * s),
          splashColor: color.withValues(alpha: 0.15),
          highlightColor: color.withValues(alpha: 0.08),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            padding: EdgeInsets.symmetric(vertical: 32 * s, horizontal: 4 * s),
            decoration: BoxDecoration(
              color: _recoveryBusy
                  ? const Color(0xFFF8FAFC)
                  : isDone
                  ? const Color(0xFFF0FDF4)
                  : Colors.white,
              borderRadius: BorderRadius.circular(16 * s),
              border: Border.all(
                color: _recoveryBusy
                    ? const Color(0xFFE2E8F0)
                    : isDone
                    ? const Color(0xFF22C55E).withValues(alpha: 0.5)
                    : color.withValues(alpha: 0.25),
                width: isDone ? 2.0 : 1.5,
              ),
              boxShadow: _recoveryBusy
                  ? []
                  : [
                      BoxShadow(
                        color: (isDone ? const Color(0xFF22C55E) : color)
                            .withValues(alpha: 0.08),
                        blurRadius: 12 * s,
                        offset: Offset(0, 4 * s),
                      ),
                    ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 번호 뱃지 (완료 시 체크 아이콘)
                Container(
                  width: 44 * s,
                  height: 44 * s,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _recoveryBusy
                        ? const Color(0xFFE2E8F0)
                        : isDone
                        ? const Color(0xFF22C55E)
                        : color.withValues(alpha: 0.15),
                  ),
                  child: Center(
                    child: isDone
                        ? Icon(Icons.check, size: 28 * s, color: Colors.white)
                        : Text(
                            num,
                            style: TextStyle(
                              fontSize: 28 * s,
                              fontWeight: FontWeight.w800,
                              color: _recoveryBusy
                                  ? const Color(0xFF94A3B8)
                                  : color,
                            ),
                          ),
                  ),
                ),
                SizedBox(height: 12 * s),
                // 아이콘
                Container(
                  width: 90 * s,
                  height: 90 * s,
                  decoration: BoxDecoration(
                    color: _recoveryBusy
                        ? const Color(0xFFF1F5F9)
                        : isDone
                        ? const Color(0xFF22C55E).withValues(alpha: 0.1)
                        : color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(18 * s),
                  ),
                  child: Icon(
                    icon,
                    color: _recoveryBusy
                        ? const Color(0xFFCBD5E1)
                        : isDone
                        ? const Color(0xFF22C55E)
                        : color,
                    size: 52 * s,
                  ),
                ),
                SizedBox(height: 10 * s),
                // 라벨
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 26 * s,
                    fontWeight: FontWeight.w700,
                    color: _recoveryBusy
                        ? const Color(0xFFCBD5E1)
                        : isDone
                        ? const Color(0xFF22C55E)
                        : const Color(0xFF334155),
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCommandCard(double s, Map<String, dynamic> step) {
    final color = step['color'] as Color;
    final icon = step['icon'] as IconData;
    final label = step['label'] as String;
    final action = step['action'] as Future<void> Function();
    final enabled = step['enabled'] as bool? ?? true;
    final recommended = step['recommended'] as bool? ?? false;

    // 복구 8단계 완료 전에는 명령 진행 버튼 비활성화
    final allRecoveryDone = _recoveryCompleted.contains('8');
    final isDisabled = _recoveryBusy || !allRecoveryDone || !enabled;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: isDisabled
            ? null
            : () async {
                setState(() {
                  _recoveryBusy = true;
                  _recoveryStatus = '$label 실행 중...';
                });
                try {
                  await action();
                  if (mounted) setState(() => _recoveryStatus = '$label 완료');
                } catch (e) {
                  if (mounted) setState(() => _recoveryStatus = '$label 실패');
                } finally {
                  if (mounted) setState(() => _recoveryBusy = false);
                }
              },
        borderRadius: BorderRadius.circular(16 * s),
        splashColor: color.withValues(alpha: 0.1),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 28 * s, vertical: 20 * s),
          decoration: BoxDecoration(
            color: isDisabled
                ? const Color(0xFFF8FAFC)
                : (recommended ? color.withValues(alpha: 0.06) : Colors.white),
            borderRadius: BorderRadius.circular(16 * s),
            border: Border.all(
              color: isDisabled
                  ? const Color(0xFFE2E8F0)
                  : (recommended ? color : color.withValues(alpha: 0.3)),
              width: recommended && !isDisabled ? 2.5 : 1.5,
            ),
            boxShadow: isDisabled
                ? []
                : [
                    BoxShadow(
                      color: color.withValues(alpha: recommended ? 0.12 : 0.06),
                      blurRadius: 10 * s,
                      offset: Offset(0, 3 * s),
                    ),
                  ],
          ),
          child: Row(
            children: [
              Container(
                width: 60 * s,
                height: 60 * s,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isDisabled
                        ? [const Color(0xFFF1F5F9), const Color(0xFFE2E8F0)]
                        : [
                            color.withValues(alpha: 0.15),
                            color.withValues(alpha: 0.08),
                          ],
                  ),
                  borderRadius: BorderRadius.circular(14 * s),
                ),
                child: Icon(
                  icon,
                  color: isDisabled ? const Color(0xFFCBD5E1) : color,
                  size: 36 * s,
                ),
              ),
              SizedBox(width: 16 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (recommended && !isDisabled)
                      Text(
                        '추천',
                        style: TextStyle(
                          fontSize: 20 * s,
                          fontWeight: FontWeight.w800,
                          color: color,
                        ),
                      ),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 34 * s,
                        fontWeight: FontWeight.w700,
                        color: isDisabled
                            ? const Color(0xFFCBD5E1)
                            : const Color(0xFF1E293B),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios,
                size: 24 * s,
                color: isDisabled
                    ? const Color(0xFFE2E8F0)
                    : const Color(0xFFCBD5E1),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMenuConfigTab() {
    final s = widget.scale;
    final configSource = ConfigService.getConfigSource();
    final shakePercent = ConfigService.getGlobalShakeTimePercent();
    final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
    final operatingMode = ConfigService.getOperatingMode();

    // 고정 정렬 순서
    const partOrder = ['한마리', '콤보', '순살', '윙박스/싱글윙', '스틱'];

    String modeName(String mode) => switch (mode) {
      'recipe' => '레시피 준수',
      'production' => '생산량',
      'ai' => 'AI (자동)',
      _ => mode,
    };

    String formatTime(int seconds) {
      if (seconds >= 60 && seconds % 60 == 0) return '${seconds ~/ 60}분';
      if (seconds >= 60) return '${seconds ~/ 60}분 ${seconds % 60}초';
      return '${seconds}초';
    }

    return FutureBuilder<List<List<MenuConfig>>>(
      future: Future.wait([
        MenuConfigRepository.getMenus(),
        ConfigService.loadSideMenuConfig(),
      ]),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final menus = snapshot.data![0];
        final sideMenus = snapshot.data![1];

        // 메뉴 정렬
        final sortedMenus = List<MenuConfig>.from(menus)
          ..sort((a, b) {
            final aPartIdx = partOrder.indexOf(a.name);
            final bPartIdx = partOrder.indexOf(b.name);
            final api = aPartIdx == -1 ? 999 : aPartIdx;
            final bpi = bPartIdx == -1 ? 999 : bPartIdx;
            if (api != bpi) return api.compareTo(bpi);
            return a.name.compareTo(b.name);
          });

        // 부위별 그룹핑 (첫 번째 메뉴만 부위 표시)
        String? lastPart;

        return Container(
          color: const Color(0xFFF8FAFC),
          child: SingleChildScrollView(
            padding: EdgeInsets.all(20 * s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 설정 소스 배지
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 20 * s,
                    vertical: 12 * s,
                  ),
                  decoration: BoxDecoration(
                    color: configSource == '서버'
                        ? const Color(0xFFE8F5E9)
                        : const Color(0xFFFFF3E0),
                    borderRadius: BorderRadius.circular(12 * s),
                    border: Border.all(
                      color: configSource == '서버'
                          ? const Color(0xFF4CAF50)
                          : const Color(0xFFFF9800),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        configSource == '서버' ? Icons.cloud_done : Icons.storage,
                        size: 28 * s,
                        color: configSource == '서버'
                            ? const Color(0xFF4CAF50)
                            : const Color(0xFFFF9800),
                      ),
                      SizedBox(width: 10 * s),
                      Text(
                        '설정 소스: $configSource',
                        style: TextStyle(
                          fontSize: 30 * s,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),

                SizedBox(height: 16 * s),

                // 글로벌 설정
                Container(
                  padding: EdgeInsets.all(16 * s),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12 * s),
                    border: Border.all(color: const Color(0xFFE0E0E0)),
                  ),
                  child: Row(
                    children: [
                      _menuConfigBadge(
                        '흔들기',
                        '${shakePercent.toStringAsFixed(0)}%',
                        const Color(0xFF2196F3),
                        s,
                      ),
                      SizedBox(width: 16 * s),
                      _menuConfigBadge(
                        '오버쿡',
                        '${overcookPercent.toStringAsFixed(0)}%',
                        const Color(0xFFF44336),
                        s,
                      ),
                      SizedBox(width: 16 * s),
                      _menuConfigBadge(
                        '운영모드',
                        modeName(operatingMode),
                        const Color(0xFF4CAF50),
                        s,
                      ),
                    ],
                  ),
                ),

                SizedBox(height: 20 * s),

                // 메뉴 테이블 헤더
                Text(
                  '메뉴 설정 (${sortedMenus.length}개)',
                  style: TextStyle(
                    fontSize: 40 * s,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF333333),
                  ),
                ),
                SizedBox(height: 10 * s),

                // 메뉴 테이블
                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12 * s),
                    border: Border.all(color: const Color(0xFFE0E0E0)),
                  ),
                  child: Column(
                    children: [
                      // 테이블 헤더
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16 * s,
                          vertical: 14 * s,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF37474F),
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(12 * s),
                          ),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 380 * s,
                              child: Text(
                                '메뉴',
                                style: TextStyle(
                                  fontSize: 34 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '조리',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 34 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '흔들기',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 34 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      // 테이블 바디
                      ...sortedMenus.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final menu = entry.value;
                        final menuName = menu.displayName;
                        final showPart = menuName != lastPart;
                        lastPart = menuName;

                        return Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 16 * s,
                            vertical: 12 * s,
                          ),
                          decoration: BoxDecoration(
                            color: idx.isEven
                                ? const Color(0xFFFAFAFA)
                                : Colors.white,
                            border: showPart && idx > 0
                                ? const Border(
                                    top: BorderSide(
                                      color: Color(0xFFBDBDBD),
                                      width: 1,
                                    ),
                                  )
                                : null,
                          ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 380 * s,
                                child: Text(
                                  showPart ? menuName : '',
                                  style: TextStyle(
                                    fontSize: 34 * s,
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF333333),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  formatTime(menu.cookTime),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 34 * s),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  formatTime(menu.shapeStartRemainingTime),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 34 * s),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),

                SizedBox(height: 20 * s),

                // 사이드 메뉴
                Text(
                  '사이드 메뉴 (${sideMenus.length}개)',
                  style: TextStyle(
                    fontSize: 40 * s,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF333333),
                  ),
                ),
                SizedBox(height: 10 * s),

                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12 * s),
                    border: Border.all(color: const Color(0xFFE0E0E0)),
                  ),
                  child: Column(
                    children: [
                      Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16 * s,
                          vertical: 14 * s,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF37474F),
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(12 * s),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text(
                                '이름',
                                style: TextStyle(
                                  fontSize: 34 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 1,
                              child: Text(
                                '조리',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 34 * s,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      ...sideMenus.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final menu = entry.value;
                        return Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 16 * s,
                            vertical: 12 * s,
                          ),
                          color: idx.isEven
                              ? const Color(0xFFFAFAFA)
                              : Colors.white,
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Text(
                                  menu.name,
                                  style: TextStyle(
                                    fontSize: 34 * s,
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF333333),
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 1,
                                child: Text(
                                  formatTime(menu.cookTime),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 34 * s),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMenuAddTab() {
    final s = widget.scale;

    return SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 20 * s),
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.all(32 * s),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16 * s),
            border: Border.all(color: const Color(0xFFE2E8F0), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 12 * s,
                offset: Offset(0, 4 * s),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 64 * s,
                    height: 64 * s,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF9800).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12 * s),
                    ),
                    child: Icon(
                      Icons.add_circle_outline,
                      color: const Color(0xFFFF9800),
                      size: 38 * s,
                    ),
                  ),
                  SizedBox(width: 18 * s),
                  Text(
                    '메뉴 추가',
                    style: TextStyle(
                      fontSize: 34 * s,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 28 * s),
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(24 * s),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12 * s),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '신규 메뉴 입력',
                      style: TextStyle(
                        fontSize: 30 * s,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF1E293B),
                      ),
                    ),
                    SizedBox(height: 18 * s),
                    Row(
                      children: [
                        Expanded(
                          child: _menuAddField(
                            controller: _menuPartController,
                            label: '메뉴',
                            hint: '예: 한마리',
                            s: s,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 16 * s),
                    Row(
                      children: [
                        Expanded(
                          child: _menuAddField(
                            controller: _menuCookController,
                            label: '조리 시간',
                            hint: '초',
                            s: s,
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        SizedBox(width: 16 * s),
                        Expanded(
                          child: _menuAddField(
                            controller: _menuShapeController,
                            label: '흔들기',
                            hint: '남은 시간(초)',
                            s: s,
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 24 * s),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _menuAddStatus,
                            style: TextStyle(
                              fontSize: 24 * s,
                              fontWeight: FontWeight.w700,
                              color: _menuAddStatus.startsWith('저장')
                                  ? const Color(0xFF2E7D32)
                                  : const Color(0xFFE74C3C),
                            ),
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: _menuAddBusy ? null : _saveCustomMenu,
                          icon: _menuAddBusy
                              ? SizedBox(
                                  width: 28 * s,
                                  height: 28 * s,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3 * s,
                                  ),
                                )
                              : Icon(Icons.save, size: 28 * s),
                          label: Text(
                            '저장',
                            style: TextStyle(
                              fontSize: 28 * s,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF9800),
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: const Color(0xFFE2E8F0),
                            padding: EdgeInsets.symmetric(
                              horizontal: 28 * s,
                              vertical: 16 * s,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menuAddField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required double s,
    TextInputType keyboardType = TextInputType.text,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      style: TextStyle(fontSize: 26 * s),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: TextStyle(
          fontSize: 24 * s,
          fontWeight: FontWeight.w600,
          color: const Color(0xFF64748B),
        ),
        hintStyle: TextStyle(fontSize: 22 * s, color: const Color(0xFF94A3B8)),
        filled: true,
        fillColor: const Color(0xFFFFFFFF),
        contentPadding: EdgeInsets.symmetric(
          horizontal: 18 * s,
          vertical: 16 * s,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10 * s),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10 * s),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
      ),
    );
  }

  int? _parseMenuSeconds(TextEditingController controller) {
    final value = int.tryParse(controller.text.trim());
    if (value == null || value < 0) return null;
    return value;
  }

  Future<void> _saveCustomMenu() async {
    final part = _menuPartController.text.trim();
    const preFryTime = 0;
    final cookTime = _parseMenuSeconds(_menuCookController);
    final shapeTime = _parseMenuSeconds(_menuShapeController);

    if (part.isEmpty) {
      setState(() => _menuAddStatus = '메뉴를 입력해주세요.');
      return;
    }
    if (cookTime == null || shapeTime == null) {
      setState(() => _menuAddStatus = '시간은 0 이상의 초 단위 숫자로 입력해주세요.');
      return;
    }
    if (cookTime <= 0) {
      setState(() => _menuAddStatus = '조리 시간은 1초 이상이어야 합니다.');
      return;
    }
    if (shapeTime > cookTime) {
      setState(() => _menuAddStatus = '흔들기 시간은 조리 시간보다 길 수 없습니다.');
      return;
    }

    setState(() {
      _menuAddBusy = true;
      _menuAddStatus = '';
    });

    try {
      final menu = MenuConfig(
        name: part,
        preFryTime: preFryTime,
        cookTime: cookTime,
        shapeStartRemainingTime: shapeTime,
      );
      await ConfigService.addCustomMenuConfig(menu);
      await ConfigService.loadMenuConfig(forceReload: true);

      _menuPartController.clear();
      _menuCookController.clear();
      _menuShapeController.clear();

      if (!mounted) return;
      setState(() {
        _menuAddStatus = '저장 완료: ${menu.displayName}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _menuAddStatus = '저장 실패: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _menuAddBusy = false;
        });
      }
    }
  }

  Widget _menuConfigBadge(String label, String value, Color color, double s) {
    return Expanded(
      child: Container(
        padding: EdgeInsets.symmetric(vertical: 10 * s, horizontal: 12 * s),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8 * s),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 22 * s,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: 4 * s),
            Text(
              value,
              style: TextStyle(
                fontSize: 30 * s,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _buildSettingCard({
    required String title,
    required String description,
    required double value,
    required double min,
    required double max,
    required String unit,
    required ValueChanged<double> onChanged,
    VoidCallback? onReset,
  }) {
    return StatefulBuilder(
      builder: (context, setState) {
        final textController = TextEditingController(
          text: value.toStringAsFixed(1),
        );

        return Container(
          padding: EdgeInsets.all(30 * widget.scale),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16 * widget.scale),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 제목과 리셋 버튼
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 45 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.black,
                    ),
                  ),
                  if (onReset != null)
                    ElevatedButton(
                      onPressed: onReset,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE5E5E5),
                        padding: EdgeInsets.symmetric(
                          horizontal: 20 * widget.scale,
                          vertical: 10 * widget.scale,
                        ),
                      ),
                      child: Text(
                        '초기값',
                        style: TextStyle(
                          fontSize: 25 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF000000),
                        ),
                      ),
                    ),
                ],
              ),
              if (description.isNotEmpty) ...[
                SizedBox(height: 15 * widget.scale),
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 30 * widget.scale,
                    color: const Color(0xDD000000),
                  ),
                ),
                SizedBox(height: 25 * widget.scale),
              ] else
                SizedBox(height: 25 * widget.scale),

              // 슬라이더와 텍스트 입력
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: value,
                      min: min,
                      max: max,
                      divisions: ((max - min) * 10).round(),
                      label: '${value.toStringAsFixed(1)}$unit',
                      onChanged: (newValue) {
                        setState(() {
                          textController.text = newValue.toStringAsFixed(1);
                        });
                        onChanged(newValue);
                      },
                    ),
                  ),
                  SizedBox(width: 20 * widget.scale),
                  SizedBox(
                    width: 120 * widget.scale,
                    child: TextField(
                      controller: textController,
                      textAlign: TextAlign.center,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: TextStyle(
                        fontSize: 40 * widget.scale,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF000000),
                      ),
                      decoration: InputDecoration(
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 15 * widget.scale,
                          vertical: 15 * widget.scale,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFFE5E7EB),
                            width: 1,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFFE5E7EB),
                            width: 1,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFF2196F3),
                            width: 2,
                          ),
                        ),
                        suffixText: unit,
                        suffixStyle: TextStyle(
                          fontSize: 30 * widget.scale,
                          color: const Color(0xFF000000),
                        ),
                      ),
                      onChanged: (text) {
                        final parsedValue = double.tryParse(text);
                        if (parsedValue != null &&
                            parsedValue >= min &&
                            parsedValue <= max) {
                          onChanged(parsedValue);
                        }
                      },
                      onSubmitted: (text) {
                        final parsedValue = double.tryParse(text);
                        if (parsedValue != null &&
                            parsedValue >= min &&
                            parsedValue <= max) {
                          onChanged(parsedValue);
                        } else {
                          textController.text = value.toStringAsFixed(1);
                        }
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSystemSettingsCard() {
    return Container(
      padding: EdgeInsets.all(30 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * widget.scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 중앙 서버 관리 배지
          Container(
            margin: EdgeInsets.only(bottom: 16 * widget.scale),
            padding: EdgeInsets.symmetric(
              horizontal: 12 * widget.scale,
              vertical: 6 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(8 * widget.scale),
              border: Border.all(
                color: const Color(0xFF3B82F6).withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_done,
                  size: 18 * widget.scale,
                  color: const Color(0xFF3B82F6),
                ),
                SizedBox(width: 6 * widget.scale),
                Text(
                  '튀김 설정은 중앙 관제 서버에서 관리됩니다',
                  style: TextStyle(
                    fontSize: 24 * widget.scale,
                    color: const Color(0xFF3B82F6),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),

          // 현재 스크립트명 표시
          if (_currentScriptName.isNotEmpty)
            Container(
              margin: EdgeInsets.only(bottom: 16 * widget.scale),
              padding: EdgeInsets.symmetric(
                horizontal: 12 * widget.scale,
                vertical: 6 * widget.scale,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFFF0FDF4),
                borderRadius: BorderRadius.circular(8 * widget.scale),
                border: Border.all(
                  color: const Color(0xFF22C55E).withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.code,
                    size: 18 * widget.scale,
                    color: const Color(0xFF22C55E),
                  ),
                  SizedBox(width: 6 * widget.scale),
                  Text(
                    '스크립트: $_currentScriptName',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      color: const Color(0xFF22C55E),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),

          _buildSettingCardContent(
            title: '흔들기 시간 설정',
            value: _shakeTimePercent,
            min: 0.0,
            max: 100.0,
            unit: '%',
            enabled: false, // 개인 조절 불가
            showSlider: false, // 슬라이더 제거
            showDecimal: false, // 소수점 제거
            description: '총 조리시간의',
            onChanged: (value) {
              setState(() {
                _shakeTimePercent = value;
                ConfigService.setGlobalShakeTimePercent(value);
              });
              _scheduleAutoSave();
            },
            onReset: null, // 리셋 버튼 숨김
          ),

          SizedBox(height: 24 * widget.scale),
          Divider(color: const Color(0xFFE5E7EB), thickness: 1),
          SizedBox(height: 20 * widget.scale),

          _buildSettingCardContent(
            title: '오버쿡 시간 설정',
            value: _overcookTimePercent,
            min: 0.0,
            max: 100.0,
            unit: '%',
            enabled: false, // 개인 조절 불가
            showSlider: false, // 슬라이더 제거
            showDecimal: false, // 소수점 제거
            description: '총 조리시간의',
            onChanged: (value) {
              setState(() {
                _overcookTimePercent = value;
                ConfigService.setGlobalOvercookTimePercent(value);
              });
              _scheduleAutoSave();
            },
            onReset: null, // 리셋 버튼 숨김
          ),

          SizedBox(height: 30 * widget.scale),
          Divider(color: const Color(0xFFE5E7EB), thickness: 1),
          SizedBox(height: 20 * widget.scale),

          // 안내음성 볼륨 설정
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '안내음성 볼륨',
                      style: TextStyle(
                        fontSize: 45 * widget.scale,
                        fontWeight: FontWeight.bold,
                        color: Colors.black,
                      ),
                    ),
                    SizedBox(height: 15 * widget.scale),
                    Row(
                      children: [
                        Icon(
                          Icons.volume_down,
                          size: 30 * widget.scale,
                          color: const Color(0xFF757575),
                        ),
                        Expanded(
                          child: Slider(
                            value: _voiceVolume,
                            min: 0.0,
                            max: 1.0,
                            divisions: 10,
                            label: '${(_voiceVolume * 100).toInt()}%',
                            onChanged: (value) async {
                              setState(() {
                                _voiceVolume = value;
                              });
                              await SoundService.instance.setVoiceVolume(value);
                            },
                          ),
                        ),
                        Icon(
                          Icons.volume_up,
                          size: 30 * widget.scale,
                          color: const Color(0xFF757575),
                        ),
                        SizedBox(width: 10 * widget.scale),
                        Text(
                          '${(_voiceVolume * 100).toInt()}%',
                          style: TextStyle(
                            fontSize: 36 * widget.scale,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF000000),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),

          SizedBox(height: 30 * widget.scale),
          Divider(color: const Color(0xFFE5E7EB), thickness: 1),
          SizedBox(height: 20 * widget.scale),
          _buildDeveloperModePanel(),
        ],
      ),
    );
  }

  /// 운영 모드 섹션 (레시피 준수 / 생산량 / AI 모드)
  Widget _buildOperatingModeSection() {
    final currentMode = ConfigService.getOperatingMode();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '운영 모드',
          style: TextStyle(
            fontSize: 45 * widget.scale,
            fontWeight: FontWeight.bold,
            color: Colors.black,
          ),
        ),
        SizedBox(height: 16 * widget.scale),
        Row(
          children: [
            _buildModeButton(
              'recipe',
              '레시피 준수',
              const Color(0xFF4CAF50),
              currentMode,
            ),
            SizedBox(width: 12 * widget.scale),
            _buildModeButton(
              'production',
              '생산량',
              const Color(0xFFFF6B35),
              currentMode,
              enabled: false,
            ),
            SizedBox(width: 12 * widget.scale),
            _buildModeButton(
              'ai',
              'AI (자동)',
              const Color(0xFF2196F3),
              currentMode,
              enabled: false,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildModeButton(
    String mode,
    String label,
    Color activeColor,
    String currentMode, {
    bool enabled = true,
  }) {
    final isSelected = currentMode == mode;
    final isDisabled = !enabled;
    return Expanded(
      child: GestureDetector(
        onTap: isDisabled
            ? null
            : () {
                setState(() {
                  ConfigService.setOperatingMode(mode);
                });
              },
        child: Opacity(
          opacity: isDisabled ? 0.4 : 1.0,
          child: Container(
            padding: EdgeInsets.symmetric(vertical: 16 * widget.scale),
            decoration: BoxDecoration(
              color: isDisabled
                  ? const Color(0xFFE0E0E0)
                  : (isSelected ? activeColor : const Color(0xFFF1F5F9)),
              borderRadius: BorderRadius.circular(12 * widget.scale),
              border: Border.all(
                color: isDisabled
                    ? const Color(0xFFBDBDBD)
                    : (isSelected ? activeColor : const Color(0xFFE2E8F0)),
                width: 1.5,
              ),
              boxShadow: isSelected && !isDisabled
                  ? [
                      BoxShadow(
                        color: activeColor.withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : [],
            ),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 34 * widget.scale,
                  fontWeight: FontWeight.w600,
                  color: isDisabled
                      ? const Color(0xFF9E9E9E)
                      : (isSelected ? Colors.white : const Color(0xFF64748B)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingCardContent({
    required String title,
    required double value,
    required double min,
    required double max,
    required String unit,
    required ValueChanged<double> onChanged,
    VoidCallback? onReset,
    bool enabled = true,
    bool showSlider = true,
    bool showDecimal = true,
    String? description, // 설명 텍스트 추가
  }) {
    return StatefulBuilder(
      builder: (context, setState) {
        final displayValue = showDecimal
            ? value.toStringAsFixed(1)
            : value.toInt().toString();
        final textController = TextEditingController(text: displayValue);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 제목과 리셋 버튼
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 45 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.black,
                  ),
                ),
                if (onReset != null && enabled)
                  ElevatedButton(
                    onPressed: enabled ? onReset : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFE5E5E5),
                      padding: EdgeInsets.symmetric(
                        horizontal: 20 * widget.scale,
                        vertical: 10 * widget.scale,
                      ),
                    ),
                    child: Text(
                      '초기값',
                      style: TextStyle(
                        fontSize: 25 * widget.scale,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF000000),
                      ),
                    ),
                  ),
              ],
            ),
            SizedBox(height: 25 * widget.scale),

            // 슬라이더와 텍스트 입력 또는 퍼센트만 표시
            if (showSlider)
              Row(
                children: [
                  Expanded(
                    child: Slider(
                      value: value,
                      min: min,
                      max: max,
                      divisions: ((max - min) * 10).round(),
                      label: '$displayValue$unit',
                      onChanged: enabled
                          ? (newValue) {
                              final newDisplayValue = showDecimal
                                  ? newValue.toStringAsFixed(1)
                                  : newValue.toInt().toString();
                              setState(() {
                                textController.text = newDisplayValue;
                              });
                              onChanged(newValue);
                            }
                          : null,
                    ),
                  ),
                  SizedBox(width: 20 * widget.scale),
                  SizedBox(
                    width: 120 * widget.scale,
                    child: TextField(
                      controller: textController,
                      enabled: enabled,
                      textAlign: TextAlign.center,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: TextStyle(
                        fontSize: 40 * widget.scale,
                        fontWeight: FontWeight.bold,
                        color: enabled
                            ? const Color(0xFF000000)
                            : const Color(0xFF9E9E9E),
                      ),
                      decoration: InputDecoration(
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 15 * widget.scale,
                          vertical: 15 * widget.scale,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFFE5E7EB),
                            width: 1,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFFE5E7EB),
                            width: 1,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            20 * widget.scale,
                          ),
                          borderSide: const BorderSide(
                            color: Color(0xFF2196F3),
                            width: 2,
                          ),
                        ),
                        suffixText: unit,
                        suffixStyle: TextStyle(
                          fontSize: 30 * widget.scale,
                          color: const Color(0xFF000000),
                        ),
                      ),
                      onChanged: (text) {
                        final parsedValue = double.tryParse(text);
                        if (parsedValue != null &&
                            parsedValue >= min &&
                            parsedValue <= max) {
                          onChanged(parsedValue);
                        }
                      },
                      onSubmitted: (text) {
                        final parsedValue = double.tryParse(text);
                        if (parsedValue != null &&
                            parsedValue >= min &&
                            parsedValue <= max) {
                          onChanged(parsedValue);
                        } else {
                          textController.text = displayValue;
                        }
                      },
                    ),
                  ),
                ],
              )
            else
              // 슬라이더 없이 퍼센트만 표시 (설명 + 퍼센트)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // 왼쪽: 설명 텍스트
                  if (description != null)
                    Expanded(
                      child: Text(
                        description,
                        style: TextStyle(
                          fontSize: 36 * widget.scale,
                          fontWeight: FontWeight.w500,
                          color: enabled
                              ? const Color(0xFF000000)
                              : const Color(0xFF9E9E9E),
                        ),
                      ),
                    ),
                  // 오른쪽: 퍼센트 값
                  Text(
                    '${value.toInt()}$unit',
                    style: TextStyle(
                      fontSize: 60 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: enabled
                          ? const Color(0xFF000000)
                          : const Color(0xFF9E9E9E),
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildDeveloperModePanel() {
    final s = widget.scale;
    final enabled = _isRobotMockMode;

    return Container(
      padding: EdgeInsets.all(18 * s),
      decoration: BoxDecoration(
        color: enabled ? const Color(0xFFE8F5E9) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(
          color: enabled ? const Color(0xFF4CAF50) : const Color(0xFFE2E8F0),
          width: 1.5 * s,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.developer_mode,
            size: 42 * s,
            color: enabled ? const Color(0xFF2E7D32) : const Color(0xFF64748B),
          ),
          SizedBox(width: 14 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '개발자 모드',
                  style: TextStyle(
                    fontSize: 34 * s,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF111827),
                  ),
                ),
                SizedBox(height: 4 * s),
                Text(
                  enabled
                      ? '로컬 로봇 모의기: 127.0.0.1'
                      : '실제 로봇 설정: assets/config/tcp_config.json',
                  style: TextStyle(
                    fontSize: 24 * s,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: 18 * s),
          if (_isSwitchingTcpMode)
            SizedBox(
              width: 46 * s,
              height: 46 * s,
              child: CircularProgressIndicator(strokeWidth: 4 * s),
            )
          else
            _buildToggleSwitch(value: enabled, onChanged: _switchRobotMockMode),
        ],
      ),
    );
  }

  Widget _buildRobotConnectionCard() {
    return Container(
      padding: EdgeInsets.all(30 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * widget.scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 제목과 실행 시간
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '로봇 상태',
                style: TextStyle(
                  fontSize: 45 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                ),
              ),
              Text(
                _formatRunTime(_runTime),
                style: TextStyle(
                  fontSize: 28 * widget.scale,
                  fontWeight: FontWeight.normal,
                  color: const Color(0xFF666666),
                ),
              ),
            ],
          ),
          SizedBox(height: 28 * widget.scale),

          LayoutBuilder(
            builder: (context, constraints) {
              final gap = 24 * widget.scale;
              final tileWidth = (constraints.maxWidth - gap) / 2;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  SizedBox(
                    width: tileWidth,
                    child: _buildConnectionStatusRow(
                      label: '로봇 명령어 포트 (29999)',
                      isConnected: _isRobotConnected,
                      isPortOccupied: _tcpService.isRobotPortOccupied,
                      onReconnect: () async {
                        await _tcpService.connectToRobot();
                        // 점유 메시지는 비동기로 오므로 잠시 대기 후 확인
                        await Future.delayed(const Duration(milliseconds: 500));
                        if (_tcpService.isRobotPortOccupied && mounted) {
                          _showInfoDialog(
                            '포트 점유 중',
                            '이전 연결이 아직 남아있습니다.\n로봇이 자동 해제할 때까지\n잠시 기다려주세요.',
                          );
                        }
                      },
                      onDisconnect: () async {
                        await _tcpService.disconnectCommandOnly();
                      },
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _buildConnectionStatusRow(
                      label: '로봇 피드백 포트 (30004)',
                      isConnected: _isRobotFeedbackConnected,
                      onReconnect: () async {
                        await _tcpService.connectToFeedback();
                      },
                      onDisconnect: () async {
                        await _tcpService.disconnectFeedback();
                      },
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _buildStatusKpiTile(
                      icon: Icons.power_settings_new,
                      title: '로봇 활성화 상태',
                      value: _isRobotEnabled ? '활성화' : '비활성화',
                      color: _isRobotEnabled
                          ? const Color(0xFF2ECC71)
                          : const Color(0xFF757575),
                      highlight: _isRobotEnabled,
                      trailing: _buildToggleSwitch(
                        value: _isRobotEnabled,
                        onChanged: _isRobotConnected
                            ? (value) {
                                if (!value && _isScriptRunning) {
                                  // 스크립트 실행 중 비활성화 시도 → 안내 팝업
                                  _showInfoDialog(
                                    '스크립트 실행 중',
                                    '스크립트를 먼저 정지해주세요',
                                  );
                                  return;
                                }
                                setState(() {
                                  _isRobotEnabled = value;
                                });
                                Future<void>.microtask(() async {
                                  await _setRobotEnabled(value);
                                });
                              }
                            : null,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _buildStatusKpiTile(
                      icon: _isScriptRunning
                          ? Icons.stop_circle
                          : Icons.play_circle,
                      title: '스크립트 실행 상태',
                      value: _isScriptRunning ? '실행 중' : '정지',
                      color: _isScriptRunning
                          ? const Color(0xFF2ECC71)
                          : const Color(0xFF757575),
                      highlight: _isScriptRunning,
                      trailing: _buildScriptControlButtons(),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _buildStatusKpiTile(
                      icon: Icons.restaurant_menu,
                      title: '메뉴 버튼',
                      value: ConfigService.isMenuButtonEnabled()
                          ? '활성화'
                          : '비활성화',
                      color: ConfigService.isMenuButtonEnabled()
                          ? const Color(0xFF2ECC71)
                          : const Color(0xFF757575),
                      highlight: ConfigService.isMenuButtonEnabled(),
                      trailing: _buildToggleSwitch(
                        value: ConfigService.isMenuButtonEnabled(),
                        onChanged: (value) {
                          setState(() {
                            ConfigService.setMenuButtonEnabled(value);
                          });
                        },
                      ),
                    ),
                  ),
                  SizedBox(width: tileWidth),
                  SizedBox(
                    width: tileWidth,
                    child: _buildStatusKpiTile(
                      icon: Icons.hub,
                      title: '스크립트 서버 (6601)',
                      value: _isServerConnected ? '연결됨' : '끊김',
                      color: _isServerConnected
                          ? const Color(0xFF2ECC71)
                          : const Color(0xFFE74C3C),
                      highlight: _isServerConnected,
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: AnimatedOpacity(
                      opacity: _isScriptRunning ? _robotModeBlinkOpacity : 1.0,
                      duration: const Duration(milliseconds: 250),
                      child: _buildStatusKpiTile(
                        icon: Icons.memory,
                        title: '로봇모드',
                        value:
                            '${_getRobotModeText(_robotModeNumber)} ($_robotModeNumber)',
                        color: _getColorForRobotMode(_robotModeNumber),
                        highlight: _isScriptRunning || _robotModeNumber == 9,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _buildStatusKpiTile(
                      icon: Icons.emergency,
                      title: '비상정지 상태',
                      value: _isEmergencyStop ? '비상정지' : '정상',
                      color: _isEmergencyStop
                          ? const Color(0xFFE74C3C)
                          : const Color(0xFF2ECC71),
                      highlight: _isEmergencyStop,
                    ),
                  ),
                  SizedBox(
                    width: constraints.maxWidth,
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(
                        horizontal: 22 * widget.scale,
                        vertical: 22 * widget.scale,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(18 * widget.scale),
                        border: Border.all(
                          color: const Color(0xFFE2E8F0),
                          width: 1.4 * widget.scale,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.035),
                            blurRadius: 12 * widget.scale,
                            offset: Offset(0, 4 * widget.scale),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '큐 상태',
                            style: TextStyle(
                              fontSize: 40 * widget.scale,
                              fontWeight: FontWeight.bold,
                              color: const Color(0xFF000000),
                            ),
                          ),
                          SizedBox(height: 15 * widget.scale),
                          // 현재 실행 중인 명령어 표시
                          if (_tcpService.currentExecutingCommand != null) ...[
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12 * widget.scale,
                                vertical: 8 * widget.scale,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFEFF6FF),
                                borderRadius: BorderRadius.circular(
                                  8 * widget.scale,
                                ),
                                border: Border.all(
                                  color: const Color(0xFF3B82F6),
                                  width: 2,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.play_arrow,
                                    size: 20 * widget.scale,
                                    color: const Color(0xFF3B82F6),
                                  ),
                                  SizedBox(width: 6 * widget.scale),
                                  Text(
                                    '실행중: ${_tcpService.commandToReadable(_tcpService.currentExecutingCommand!.toUpperCase()) ?? _tcpService.currentExecutingCommand}',
                                    style: TextStyle(
                                      fontSize: 32 * widget.scale,
                                      fontWeight: FontWeight.bold,
                                      color: const Color(0xFF1D4ED8),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: 10 * widget.scale),
                          ],
                          // 비상정지로 중단된 명령어 표시
                          if (_tcpService.lastWorkCommandBeforeCollision !=
                              null) ...[
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12 * widget.scale,
                                vertical: 8 * widget.scale,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFF3E0),
                                borderRadius: BorderRadius.circular(
                                  8 * widget.scale,
                                ),
                                border: Border.all(
                                  color: const Color(0xFFE65100),
                                  width: 2,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.warning_amber_rounded,
                                    size: 20 * widget.scale,
                                    color: const Color(0xFFE65100),
                                  ),
                                  SizedBox(width: 6 * widget.scale),
                                  Text(
                                    '중단: ${_tcpService.basketManipulationInfo ?? _tcpService.lastWorkCommandBeforeCollision}',
                                    style: TextStyle(
                                      fontSize: 32 * widget.scale,
                                      fontWeight: FontWeight.bold,
                                      color: const Color(0xFFE65100),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: 10 * widget.scale),
                          ],
                          // 재수행 슬롯 명령어 표시 (큐와 별도)
                          if (_tcpService.reexecutionCommand != null) ...[
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12 * widget.scale,
                                vertical: 8 * widget.scale,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFCE4EC),
                                borderRadius: BorderRadius.circular(
                                  8 * widget.scale,
                                ),
                                border: Border.all(
                                  color: const Color(0xFFC62828),
                                  width: 2,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.replay,
                                    size: 20 * widget.scale,
                                    color: const Color(0xFFC62828),
                                  ),
                                  SizedBox(width: 6 * widget.scale),
                                  Text(
                                    '재수행: ${_tcpService.basketManipulationInfo ?? _tcpService.reexecutionCommand}',
                                    style: TextStyle(
                                      fontSize: 32 * widget.scale,
                                      fontWeight: FontWeight.bold,
                                      color: const Color(0xFFC62828),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(height: 10 * widget.scale),
                          ],
                          if (_queueLength == 0 &&
                              _tcpService.currentExecutingCommand == null &&
                              _tcpService.lastWorkCommandBeforeCollision ==
                                  null &&
                              _tcpService.reexecutionCommand == null)
                            Text(
                              '비어있음',
                              style: TextStyle(
                                fontSize: 35 * widget.scale,
                                color: const Color(0xFF2ECC71),
                                fontWeight: FontWeight.bold,
                              ),
                            )
                          else if (_queueLength > 0)
                            Builder(
                              builder: (context) {
                                // 실행 중인 명령어는 큐 목록에서 제외 (중복 표시 방지)
                                final executing =
                                    _tcpService.currentExecutingCommand;
                                final displayQueue = _tcpService.queueCommands
                                    .where((cmd) => cmd != executing)
                                    .toList();
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (displayQueue.isNotEmpty) ...[
                                      Text(
                                        '대기중 (${displayQueue.length}개)',
                                        style: TextStyle(
                                          fontSize: 30 * widget.scale,
                                          color: const Color(0xFF64748B),
                                        ),
                                      ),
                                      SizedBox(height: 8 * widget.scale),
                                      Wrap(
                                        spacing: 10 * widget.scale,
                                        runSpacing: 10 * widget.scale,
                                        children: displayQueue.map((command) {
                                          return Container(
                                            padding: EdgeInsets.symmetric(
                                              horizontal: 12 * widget.scale,
                                              vertical: 8 * widget.scale,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFF1F5F9),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    8 * widget.scale,
                                                  ),
                                              border: Border.all(
                                                color: const Color(0xFFE2E8F0),
                                                width: 1,
                                              ),
                                            ),
                                            child: Text(
                                              _tcpService.commandToReadable(
                                                    command.toUpperCase(),
                                                  ) ??
                                                  command,
                                              style: TextStyle(
                                                fontSize: 32 * widget.scale,
                                                color: const Color(0xFF334155),
                                              ),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  // 로봇 모드 번호를 텍스트로 변환
  String _getRobotModeText(int robotMode) {
    const robotModes = {
      1: "초기화",
      2: "브레이크 열림",
      3: "전원 끄기",
      4: "비활성화",
      5: "활성화",
      6: "직접교시 모드",
      7: "실행 모드",
      8: "싱글 모션",
      9: "에러 감지",
      10: "일시정지",
      11: "충돌 감지",
    };
    return robotModes[robotMode] ?? "알 수 없음";
  }

  // 로봇 모드에 따른 색상 반환
  Color _getColorForRobotMode(int robotMode) {
    switch (robotMode) {
      case 1: // 초기화
        return const Color(0xFF95A5A6); // 회색
      case 2: // 브레이크 열림
        return const Color(0xFF95A5A6); // 회색
      case 3: // 전원 끄기
        return const Color(0xFF95A5A6); // 회색
      case 4: // 비활성화
        return const Color(0xFF2196F3); // 파란색
      case 5: // 활성화
        return const Color(0xFF2ECC71); // 초록색
      case 6: // 직접교시 모드
        return const Color(0xFF9C27B0); // 보라색
      case 7: // 실행 모드
        return const Color(0xFF2ECC71); // 초록색
      case 8: // 싱글 모션
        return const Color(0xFF00BCD4); // 청록색
      case 9: // 에러 감지
        return const Color(0xFFE74C3C); // 빨간색
      case 10: // 일시정지
        return const Color(0xFFF39C12); // 주황색
      case 11: // 충돌 감지
        return const Color(0xFFFFC107); // 노란색
      default:
        return const Color(0xFF95A5A6); // 회색
    }
  }

  /// 통일된 안내 팝업 (확인 버튼만, 스크립트 정지 팝업과 동일 스타일)
  void _showAdminPasswordDialog() {
    final scale = widget.scale;
    const accentColor = Color(0xFFFF5722);
    String input = '';

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Widget buildKey(
            String label, {
            VoidCallback? onTap,
            Color? bg,
            Color? fg,
          }) {
            return Expanded(
              child: Padding(
                padding: EdgeInsets.all(6 * scale),
                child: SizedBox(
                  height: 110 * scale,
                  child: Material(
                    color: bg ?? const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(15 * scale),
                    child: InkWell(
                      onTap: onTap,
                      borderRadius: BorderRadius.circular(15 * scale),
                      child: Center(
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 48 * scale,
                            fontWeight: FontWeight.bold,
                            color: fg ?? const Color(0xFF334155),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          void press(String d) {
            if (input.length < 6)
              setDialogState(() {
                input += d;
              });
          }

          void backspace() {
            if (input.isNotEmpty)
              setDialogState(() {
                input = input.substring(0, input.length - 1);
              });
          }

          void submit() {
            if (input == _adminPassword) {
              setState(() {
                _isAdminMode = true;
              });
              Navigator.of(ctx).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('관리자 모드 활성화'),
                  duration: Duration(seconds: 2),
                ),
              );
            } else {
              setDialogState(() {
                input = '';
              });
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('비밀번호가 틀렸습니다'),
                  duration: Duration(seconds: 2),
                ),
              );
            }
          }

          return Dialog(
            backgroundColor: Colors.transparent,
            child: Container(
              width: 900 * scale,
              padding: EdgeInsets.all(40 * scale),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(30 * scale),
                border: Border.all(color: accentColor, width: 3 * scale),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '관리자 인증',
                    style: TextStyle(
                      fontSize: 52 * scale,
                      fontWeight: FontWeight.bold,
                      color: accentColor,
                    ),
                  ),
                  SizedBox(height: 10 * scale),
                  Text(
                    '관리자 비밀번호를 입력하세요',
                    style: TextStyle(
                      fontSize: 26 * scale,
                      color: const Color(0xFF666666),
                    ),
                  ),
                  SizedBox(height: 20 * scale),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(4, (i) {
                      final filled = i < input.length;
                      return Container(
                        margin: EdgeInsets.symmetric(horizontal: 15 * scale),
                        width: 40 * scale,
                        height: 40 * scale,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: filled ? accentColor : Colors.transparent,
                          border: Border.all(
                            color: accentColor,
                            width: 3 * scale,
                          ),
                        ),
                      );
                    }),
                  ),
                  SizedBox(height: 25 * scale),
                  Row(
                    children: [
                      buildKey('1', onTap: () => press('1')),
                      buildKey('2', onTap: () => press('2')),
                      buildKey('3', onTap: () => press('3')),
                    ],
                  ),
                  Row(
                    children: [
                      buildKey('4', onTap: () => press('4')),
                      buildKey('5', onTap: () => press('5')),
                      buildKey('6', onTap: () => press('6')),
                    ],
                  ),
                  Row(
                    children: [
                      buildKey('7', onTap: () => press('7')),
                      buildKey('8', onTap: () => press('8')),
                      buildKey('9', onTap: () => press('9')),
                    ],
                  ),
                  Row(
                    children: [
                      buildKey(
                        '⌫',
                        onTap: backspace,
                        bg: const Color(0xFFFFE0E0),
                        fg: accentColor,
                      ),
                      buildKey('0', onTap: () => press('0')),
                      buildKey(
                        '✓',
                        onTap: submit,
                        bg: accentColor,
                        fg: Colors.white,
                      ),
                    ],
                  ),
                  SizedBox(height: 15 * scale),
                  SizedBox(
                    width: double.infinity,
                    height: 80 * scale,
                    child: TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xFFE0E0E0),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15 * scale),
                        ),
                      ),
                      child: Text(
                        '취소',
                        style: TextStyle(
                          fontSize: 32 * scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.black,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showInfoDialog(String title, String message) async {
    if (!mounted) return;
    final s = widget.scale;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: 1000 * s,
          padding: EdgeInsets.all(60 * s),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(30 * s),
            border: Border.all(color: Colors.black, width: 3 * s),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 20 * s,
                spreadRadius: 5 * s,
                offset: Offset(0, 5 * s),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 65 * s,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                  letterSpacing: 2 * s,
                ),
              ),
              SizedBox(height: 30 * s),
              Container(
                height: 2 * s,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * s),
              ),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 48 * s,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF333333),
                ),
              ),
              SizedBox(height: 40 * s),
              Container(
                width: double.infinity,
                height: 110 * s,
                decoration: BoxDecoration(
                  color: const Color(0xFFE0E0E0),
                  borderRadius: BorderRadius.circular(25 * s),
                  border: Border.all(color: Colors.black, width: 2 * s),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => Navigator.pop(ctx),
                    borderRadius: BorderRadius.circular(25 * s),
                    child: Center(
                      child: Text(
                        '확인',
                        style: TextStyle(
                          fontSize: 44 * s,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF333333),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 스크립트/매크로 실행 전 로봇 상태 사전체크.
  /// 로봇 포트 미연결 또는 로봇 비활성화 시 안내 팝업을 띄우고 false 반환.
  /// 모든 조건 충족 시 true 반환.
  Future<bool> _checkRobotReadyOrShowDialog() async {
    if (!_isRobotConnected) {
      await _showInfoDialog('연결 필요', '로봇 명령어 포트를 먼저\n연결해주세요');
      return false;
    }
    if (!_isRobotEnabled) {
      await _showInfoDialog('활성화 필요', '로봇을 먼저 활성화해주세요');
      return false;
    }
    return true;
  }

  Future<void> _setRobotEnabled(bool value) async {
    if (value) {
      if (_robotModeNumber == 10) {
        await _tcpService.continueScript();
      } else {
        await _tcpService.enableRobot();
      }
      return;
    }
    await _tcpService.disableRobot();
  }

  Future<void> _toggleScriptRunning(bool value) async {
    if (value) {
      final ready = await _checkRobotReadyOrShowDialog();
      if (!ready) return;
      await _tcpService.runScript();
      return;
    }

    final confirm = await _confirmStopScript();
    if (confirm == true) {
      await _tcpService.stopScript(suppressRecoveryDialog: true);
    }
  }

  Widget _buildScriptControlButtons() {
    final s = widget.scale;
    return SizedBox(
      width: 360 * s,
      child: Row(
        children: [
          Expanded(
            child: _buildScriptControlButton(
              icon: Icons.play_arrow,
              label: '실행',
              color: const Color(0xFF16A34A),
              onTap: () => _toggleScriptRunning(true),
            ),
          ),
          SizedBox(width: 14 * s),
          Expanded(
            child: _buildScriptControlButton(
              icon: Icons.stop,
              label: '중지',
              color: const Color(0xFFEF4444),
              onTap: () => _toggleScriptRunning(false),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScriptControlButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    final s = widget.scale;
    final enabled = onTap != null;
    final effectiveColor = enabled ? color : const Color(0xFFCBD5E1);

    return SizedBox(
      height: 82 * s,
      child: Material(
        color: effectiveColor,
        borderRadius: BorderRadius.circular(14 * s),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14 * s),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 10 * s),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 30 * s,
                  color: enabled ? Colors.white : const Color(0xFF64748B),
                ),
                SizedBox(width: 6 * s),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 26 * s,
                      fontWeight: FontWeight.w800,
                      color: enabled ? Colors.white : const Color(0xFF64748B),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<bool?> _confirmStopScript() {
    final s = widget.scale;
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: 1000 * s,
          padding: EdgeInsets.all(60 * s),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(30 * s),
            border: Border.all(color: Colors.black, width: 3 * s),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 20 * s,
                spreadRadius: 5 * s,
                offset: Offset(0, 5 * s),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '스크립트 정지',
                style: TextStyle(
                  fontSize: 65 * s,
                  fontWeight: FontWeight.bold,
                  color: Colors.black,
                  letterSpacing: 2 * s,
                ),
              ),
              SizedBox(height: 30 * s),
              Container(
                height: 2 * s,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * s),
              ),
              Text(
                '스크립트를 정지하시겠습니까?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 48 * s,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF333333),
                ),
              ),
              SizedBox(height: 40 * s),
              Row(
                children: [
                  Expanded(
                    child: _buildDialogActionButton(
                      label: '취소',
                      backgroundColor: const Color(0xFFE0E0E0),
                      foregroundColor: const Color(0xFF333333),
                      onTap: () => Navigator.pop(ctx, false),
                    ),
                  ),
                  SizedBox(width: 20 * s),
                  Expanded(
                    child: _buildDialogActionButton(
                      label: '정지',
                      backgroundColor: const Color(0xFFEF4444),
                      foregroundColor: Colors.white,
                      onTap: () => Navigator.pop(ctx, true),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDialogActionButton({
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
    required VoidCallback onTap,
  }) {
    final s = widget.scale;
    return Container(
      height: 110 * s,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(25 * s),
        border: Border.all(color: Colors.black, width: 2 * s),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(25 * s),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 44 * s,
                fontWeight: FontWeight.bold,
                color: foregroundColor,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusKpiTile({
    required IconData icon,
    required String title,
    required String value,
    required Color color,
    Widget? trailing,
    bool highlight = false,
  }) {
    final s = widget.scale;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 24 * s, vertical: 24 * s),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * s),
        border: Border.all(
          color: highlight
              ? color.withValues(alpha: 0.45)
              : const Color(0xFFE2E8F0),
          width: 1.6 * s,
        ),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: highlight ? 0.12 : 0.05),
            blurRadius: 14 * s,
            offset: Offset(0, 5 * s),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 70 * s,
                height: 70 * s,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16 * s),
                ),
                child: Icon(icon, color: color, size: 38 * s),
              ),
              SizedBox(width: 18 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 25 * s,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF64748B),
                      ),
                    ),
                    SizedBox(height: 7 * s),
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 39 * s,
                        fontWeight: FontWeight.w900,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (trailing != null) ...[
            SizedBox(height: 18 * s),
            Align(alignment: Alignment.centerRight, child: trailing),
          ],
        ],
      ),
    );
  }

  Widget _buildConnectionStatusRow({
    required String label,
    required bool isConnected,
    required VoidCallback onReconnect,
    VoidCallback? onDisconnect,
    bool isPortOccupied = false,
  }) {
    // 포트 점유 중이면 주황색 LED
    final Color ledColor = isConnected
        ? const Color(0xFF2ECC71)
        : isPortOccupied
        ? const Color(0xFFFF9800)
        : const Color(0xFFE74C3C);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStatusKpiTile(
          icon: Icons.settings_ethernet,
          title: label,
          value: isConnected
              ? '연결됨'
              : isPortOccupied
              ? '점유 중'
              : '끊김',
          color: ledColor,
          highlight: isConnected,
          trailing: _buildToggleSwitch(
            value: isConnected,
            onChanged: (value) {
              if (value && !isConnected) {
                onReconnect();
              } else if (!value && isConnected && onDisconnect != null) {
                onDisconnect();
              }
            },
          ),
        ),
        // 포트 점유 안내 + 재연결 버튼
        if (isPortOccupied && !isConnected)
          Padding(
            padding: EdgeInsets.only(
              top: 10 * widget.scale,
              left: 40 * widget.scale,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '⚠ 포트 점유 중 · 30초 간격 자동 재시도',
                    style: TextStyle(
                      fontSize: 32 * widget.scale,
                      color: const Color(0xFFFF9800),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                SizedBox(width: 15 * widget.scale),
                GestureDetector(
                  onTap: onReconnect,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 30 * widget.scale,
                      vertical: 12 * widget.scale,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF9800),
                      borderRadius: BorderRadius.circular(8 * widget.scale),
                    ),
                    child: Text(
                      '즉시 재연결',
                      style: TextStyle(
                        fontSize: 32 * widget.scale,
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // 커스텀 토글 스위치 위젯
  Widget _buildToggleSwitch({
    required bool value,
    ValueChanged<bool>? onChanged,
  }) {
    final enabled = onChanged != null;
    final width = 190 * widget.scale;
    final height = 90 * widget.scale;
    final padding = 6 * widget.scale;
    final knobSize = height - (padding * 2);

    return GestureDetector(
      onTap: onChanged != null ? () => onChanged(!value) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(height / 2),
          color: !enabled
              ? const Color(0xFFE2E8F0)
              : value
              ? const Color(0xFF16A34A)
              : const Color(0xFFCBD5E1),
          border: Border.all(
            color: value ? const Color(0xFF15803D) : const Color(0xFF94A3B8),
            width: 1.5 * widget.scale,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: enabled ? 0.16 : 0.06),
              blurRadius: 12 * widget.scale,
              offset: Offset(0, 4 * widget.scale),
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 18 * widget.scale),
                child: Align(
                  alignment: value
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  child: Text(
                    value ? 'ON' : 'OFF',
                    style: TextStyle(
                      fontSize: 23 * widget.scale,
                      fontWeight: FontWeight.w800,
                      color: value ? Colors.white : const Color(0xFF475569),
                    ),
                  ),
                ),
              ),
            ),
            AnimatedPositioned(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              left: value ? width - knobSize - padding : padding,
              top: padding,
              child: Container(
                width: knobSize,
                height: knobSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.22),
                      blurRadius: 10 * widget.scale,
                      offset: Offset(0, 3 * widget.scale),
                    ),
                  ],
                ),
                child: Icon(
                  value ? Icons.check : Icons.close,
                  size: 34 * widget.scale,
                  color: value
                      ? const Color(0xFF16A34A)
                      : const Color(0xFF94A3B8),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 버튼 행 생성 (구버전 6열 배치) - 현재 미사용(2열 Grid로 전환)
  // ignore: unused_element
  List<Widget> _buildButtonRows() {
    final buttons = _buildAllButtons();
    final rows = <Widget>[];

    for (int i = 0; i < buttons.length; i += 6) {
      final endIndex = i + 6 > buttons.length ? buttons.length : i + 6;
      final rowButtons = buttons.sublist(i, endIndex);
      final rowChildren = <Widget>[];

      for (int j = 0; j < rowButtons.length; j++) {
        rowChildren.add(Expanded(child: rowButtons[j]));
        if (j < rowButtons.length - 1) {
          rowChildren.add(SizedBox(width: 10 * widget.scale));
        }
      }

      rows.add(Row(children: rowChildren));
      if (endIndex < buttons.length) {
        rows.add(SizedBox(height: 15 * widget.scale));
      }
    }

    return rows;
  }

  // 모든 버튼 생성
  List<Widget> _buildAllButtons() {
    ButtonStyle _robotControlButtonStyle(Color backgroundColor) {
      return ElevatedButton.styleFrom(
        backgroundColor: backgroundColor,
        foregroundColor: Colors.white,
        elevation: 0,
        padding: EdgeInsets.symmetric(vertical: 34 * widget.scale),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16 * widget.scale),
        ),
      );
    }

    return [
      // 연결
      ElevatedButton(
        onPressed: () async {
          await _tcpService.connectToRobot();
          await _tcpService.connectToFeedback();
        },
        style: _robotControlButtonStyle(const Color(0xFF2196F3)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.link, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '연결',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 로봇 활성화
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _setRobotEnabled(true);
              }
            : null,
        style: _robotControlButtonStyle(
          _isRobotConnected ? const Color(0xFF4CAF50) : const Color(0xFF757575),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.power, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '로봇 활성화',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 로봇 비활성화
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.disableRobot();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF757575)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.power_off, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '로봇 비활성화',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 스크립트 실행
      ElevatedButton(
        onPressed: () async {
          final ready = await _checkRobotReadyOrShowDialog();
          if (!ready) return;
          await _tcpService.runScript();
        },
        style: _robotControlButtonStyle(const Color(0xFF4CAF50)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.play_arrow,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '스크립트 실행',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 스크립트 정지
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.stopScript(suppressRecoveryDialog: true);
              }
            : null,
        style: _robotControlButtonStyle(
          _isRobotConnected ? const Color(0xFFF44336) : const Color(0xFF757575),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.stop, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '스크립트 정지',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 테스트 매크로 (테스트 메뉴 × 60마리)
      ElevatedButton(
        onPressed: () async {
          final macroService = MacroService.instance;
          if (!macroService.isMacroRunning) {
            final ready = await _checkRobotReadyOrShowDialog();
            if (!ready) return;
          }
          macroService.toggleTestMacro();
        },
        style: _robotControlButtonStyle(const Color(0xFFFF5722)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.play_circle_outline,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '테스트 매크로',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 순차 메뉴 매크로 (3시간, 매번 다른 메뉴, 테스트 메뉴 제외)
      ElevatedButton(
        onPressed: () async {
          final macroService = MacroService.instance;
          if (!macroService.isMacroRunning) {
            final ready = await _checkRobotReadyOrShowDialog();
            if (!ready) return;
          }
          macroService.toggleSequentialMacro();
        },
        style: _robotControlButtonStyle(const Color(0xFF9C27B0)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.shuffle, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '순차 매크로',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 시연 모션 매크로 (토출 완료 후 다음 투입)
      ElevatedButton(
        onPressed: () async {
          final macroService = MacroService.instance;
          if (!macroService.isMacroRunning) {
            final ready = await _checkRobotReadyOrShowDialog();
            if (!ready) return;
          }
          macroService.toggleMotionDemoMacro();
        },
        style: _robotControlButtonStyle(const Color(0xFF00BCD4)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.motion_photos_auto,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '시연 모션',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 로봇 모드 확인
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.sendCommand('RobotMode()');
                final sub = _tcpService.commandStream.listen((response) {
                  if (response.contains('RobotMode')) {
                    final match = RegExp(
                      r'\{(\d+)\},RobotMode\(\)',
                    ).firstMatch(response);
                    if (match != null) {
                      final mode = int.tryParse(match.group(1) ?? '') ?? 0;
                      final now = DateTime.now().toString().substring(11, 19);
                      setState(() {
                        _statusLogs.insert(
                          0,
                          '[$now] 로봇모드: ${_getRobotModeText(mode)} ($mode)',
                        );
                        if (_statusLogs.length > 50) _statusLogs.removeLast();
                      });
                    }
                  }
                });
                await Future.delayed(const Duration(seconds: 3));
                await sub.cancel();
              }
            : null,
        style: _robotControlButtonStyle(
          _isRobotConnected ? const Color(0xFF9C27B0) : const Color(0xFF757575),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.info_outline,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '로봇 모드 확인',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 에러 ID 확인
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.sendCommand('GetErrorID()');
                final sub = _tcpService.commandStream.listen((response) {
                  if (response.contains('GetErrorID')) {
                    final now = DateTime.now().toString().substring(11, 19);
                    // GetErrorID 응답 파싱: "0,{에러코드},GetErrorID();"
                    final match = RegExp(
                      r'\{([^}]*)\},GetErrorID\(\)',
                    ).firstMatch(response);
                    final errorInfo = match != null
                        ? match.group(1) ?? response
                        : response;
                    setState(() {
                      _statusLogs.insert(0, '[$now] 에러ID: $errorInfo');
                      if (_statusLogs.length > 50) _statusLogs.removeLast();
                    });
                  }
                });
                await Future.delayed(const Duration(seconds: 3));
                await sub.cancel();
              }
            : null,
        style: _robotControlButtonStyle(
          _isRobotConnected ? const Color(0xFFE91E63) : const Color(0xFF757575),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.bug_report,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '에러 ID 확인',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 홈 포즈
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.moveToHomePose();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF2196F3)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.home, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '홈 포즈',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 일시정지
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.pause();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFFFF9800)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.pause, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '일시정지',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 재개
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.resume();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF4CAF50)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.play_arrow,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '재개',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 경보 해제
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.clearError();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF757575)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.clear, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '경보 해제',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 비상정지
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.emergencyStop();
                SoundService.instance.playEmergencyStop();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFFF44336)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.warning, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '비상정지',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 비상정지 해제
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.emergencyRelease();
                SoundService.instance.playEmergencyRelease();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFFFF9800)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.refresh, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '비상정지 해제',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 그리퍼 열기 (모든 상황에서 동작: 비상정지, 충돌, 일반 상황 모두)
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                debugPrint(
                  '🔧 그리퍼 열기 버튼 클릭 (비상정지: $_isEmergencyStop, 연결: $_isRobotConnected)',
                );
                await _tcpService.controlGripper('open_1');
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF4CAF50)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.open_in_full,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '그리퍼 열기',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 그리퍼 닫기
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                await _tcpService.controlGripper('close_1');
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFFF57C00)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.close_fullscreen,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              '그리퍼 닫기',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // Continue (일시정지 해제)
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                debugPrint('▶️ Continue 버튼 클릭 (로봇모드: $_robotModeNumber)');
                await _tcpService.continueScript();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF00BCD4)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.play_arrow,
              color: Colors.white,
              size: 35 * widget.scale,
            ),
            SizedBox(width: 8 * widget.scale),
            Text(
              'Continue',
              style: TextStyle(
                fontSize: 28 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 마지막 작업 명령 재수행
      ElevatedButton(
        onPressed: _isRobotConnected
            ? () async {
                // 재수행 전에 현재 진행중/예약 메시지는 즉시 정리 (사용자 의도: "지금 상태 무시하고 다시 시작")
                final homePageState = HomePage.instance;
                final lastWork = _tcpService.getLastWorkCommand();
                homePageState?.clearInProgressUiForReexecute(command: lastWork);

                await _tcpService.reexecutePendingCommand();
              }
            : null,
        style: _robotControlButtonStyle(const Color(0xFF3F51B5)),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.replay, color: Colors.white, size: 35 * widget.scale),
            SizedBox(width: 8 * widget.scale),
            Text(
              '마지막 명령 재수행',
              style: TextStyle(
                fontSize: 26 * widget.scale,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
      // 1~6번 바스켓 그립 테스트 토글 (CLEAN_UP / CLEAN_DOWN)
      // 조건: 로봇 연결 + 큐 비어있음 + 실행중 아님 + 모든 바스켓 비어있음 (또는 이미 활성중인 테스트 해제)
      for (int i = 0; i < 6; i++)
        Builder(
          builder: (context) {
            final isIdle =
                !_tcpService.isRunning && _tcpService.queueLength == 0;
            final allEmpty = HomePage.instance?.isAllBasketsEmpty ?? false;
            final canActivate = _isRobotConnected && isIdle && allEmpty;
            final canPress =
                (canActivate && _activeCleanBasket == -1) ||
                (_activeCleanBasket == i && _isRobotConnected);
            return ElevatedButton(
              onPressed: canPress
                  ? () {
                      if (_activeCleanBasket == i) {
                        // 해제: CLEAN_DOWN 전송
                        _tcpService.sendMessage('CLEAN_DOWN_$i');
                        _tcpService.setGripTesting(false);
                        setState(() {
                          _activeCleanBasket = -1;
                        });
                      } else {
                        // 시작: CLEAN_UP 전송
                        _tcpService.sendMessage('CLEAN_UP_$i');
                        _tcpService.setGripTesting(true);
                        setState(() {
                          _activeCleanBasket = i;
                        });
                      }
                    }
                  : null,
              style: _robotControlButtonStyle(
                _activeCleanBasket == i
                    ? const Color(0xFFF44336) // 활성 중: 빨간색
                    : canActivate
                    ? const Color(0xFF00897B)
                    : const Color(0xFF757575),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _activeCleanBasket == i
                        ? Icons.stop
                        : Icons.precision_manufacturing,
                    color: Colors.white,
                    size: 35 * widget.scale,
                  ),
                  SizedBox(width: 8 * widget.scale),
                  Text(
                    _activeCleanBasket == i
                        ? '${i + 1}번 테스트 해제'
                        : '${i + 1}번 그립테스트',
                    style: TextStyle(
                      fontSize: 28 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
    ];
  }

  Widget _buildSectionHeader(String title, IconData icon, Color color) {
    return Padding(
      padding: EdgeInsets.only(
        top: 24 * widget.scale,
        bottom: 14 * widget.scale,
      ),
      child: Row(
        children: [
          Icon(icon, size: 28 * widget.scale, color: color),
          SizedBox(width: 8 * widget.scale),
          Text(
            title,
            style: TextStyle(
              fontSize: 30 * widget.scale,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          SizedBox(width: 12 * widget.scale),
          Expanded(
            child: Container(height: 1, color: color.withValues(alpha: 0.3)),
          ),
        ],
      ),
    );
  }

  Widget _buildButtonGrid(List<Widget> buttons) {
    return GridView.count(
      crossAxisCount: 4,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisSpacing: 16 * widget.scale,
      mainAxisSpacing: 18 * widget.scale,
      childAspectRatio: 1.35,
      children: buttons,
    );
  }

  Widget _buildRobotControlCard() {
    final all = _buildAllButtons();

    return Container(
      padding: EdgeInsets.all(30 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * widget.scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '로봇 제어',
            style: TextStyle(
              fontSize: 45 * widget.scale,
              fontWeight: FontWeight.bold,
              color: Colors.black,
            ),
          ),
          SizedBox(height: 8 * widget.scale),
          Text(
            '로봇을 직접 제어합니다. 주의해서 사용하세요.',
            style: TextStyle(
              fontSize: 30 * widget.scale,
              color: const Color(0xDD000000),
            ),
          ),
          SizedBox(height: 10 * widget.scale),

          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 연결 / 기본
                  _buildSectionHeader(
                    '연결 / 기본',
                    Icons.link,
                    const Color(0xFF2196F3),
                  ),
                  _buildButtonGrid([all[0], all[1], all[2]]),

                  // 스크립트
                  _buildSectionHeader(
                    '스크립트',
                    Icons.play_arrow,
                    const Color(0xFF4CAF50),
                  ),
                  _buildButtonGrid([all[3], all[4]]),

                  // 동작 제어
                  _buildSectionHeader(
                    '동작 제어',
                    Icons.gamepad,
                    const Color(0xFF2196F3),
                  ),
                  _buildButtonGrid([
                    all[10],
                    all[11],
                    all[12],
                    all[18],
                    all[19],
                  ]),

                  // 비상 / 알람
                  _buildSectionHeader(
                    '비상 / 알람',
                    Icons.warning_amber,
                    const Color(0xFFF44336),
                  ),
                  _buildButtonGrid([all[14], all[15], all[13]]),

                  // 상태 확인
                  _buildSectionHeader(
                    '상태 확인',
                    Icons.monitor_heart,
                    const Color(0xFF9C27B0),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 로봇 모드 확인 버튼 + 로그
                      Expanded(
                        child: Column(
                          children: [
                            SizedBox(
                              width: double.infinity,
                              height: 80 * widget.scale,
                              child: all[8],
                            ),
                            SizedBox(height: 10 * widget.scale),
                            _buildStatusLogBox(widget.scale, false),
                          ],
                        ),
                      ),
                      SizedBox(width: 15 * widget.scale),
                      // 에러 ID 확인 버튼 + 로그
                      Expanded(
                        child: Column(
                          children: [
                            SizedBox(
                              width: double.infinity,
                              height: 80 * widget.scale,
                              child: all[9],
                            ),
                            SizedBox(height: 10 * widget.scale),
                            _buildStatusLogBox(widget.scale, true),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusLogBox(double s, bool isError) {
    final logs = _statusLogs
        .where((l) => isError ? l.contains('에러') : !l.contains('에러'))
        .toList();
    return Container(
      height: 250 * s,
      padding: EdgeInsets.all(10 * s),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(8 * s),
        border: Border.all(color: const Color(0xFF333333)),
      ),
      child: logs.isEmpty
          ? Center(
              child: Text(
                isError ? '에러 ID 조회' : '로봇 모드 조회',
                style: TextStyle(
                  fontSize: 20 * s,
                  color: const Color(0xFF666666),
                ),
              ),
            )
          : ListView.builder(
              itemCount: logs.length,
              itemBuilder: (context, index) => Padding(
                padding: EdgeInsets.only(bottom: 3 * s),
                child: Text(
                  logs[index],
                  style: TextStyle(
                    fontSize: 20 * s,
                    fontFamily: 'monospace',
                    color: isError
                        ? const Color(0xFFFF6B6B)
                        : const Color(0xFF4EC9B0),
                  ),
                ),
              ),
            ),
    );
  }

  /// 상태 / 테스트 카드 (오른쪽 박스)
  Widget _buildRobotStatusCard() {
    final all = _buildAllButtons();

    return Container(
      padding: EdgeInsets.all(30 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16 * widget.scale),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _isAdminMode ? '상태 / 테스트 (관리자)' : '상태 / 테스트',
                style: TextStyle(
                  fontSize: 45 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: _isAdminMode ? const Color(0xFFFF5722) : Colors.black,
                ),
              ),
              GestureDetector(
                onTap: () {
                  if (_isAdminMode) {
                    setState(() {
                      _isAdminMode = false;
                    });
                  } else {
                    _showAdminPasswordDialog();
                  }
                },
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 16 * widget.scale,
                    vertical: 8 * widget.scale,
                  ),
                  decoration: BoxDecoration(
                    color: _isAdminMode
                        ? const Color(0xFFFF5722).withValues(alpha: 0.1)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(8 * widget.scale),
                    border: Border.all(
                      color: _isAdminMode
                          ? const Color(0xFFFF5722)
                          : const Color(0xFFE2E8F0),
                    ),
                  ),
                  child: Text(
                    _isAdminMode ? '관리자 해제' : '관리자',
                    style: TextStyle(
                      fontSize: 28 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: _isAdminMode
                          ? const Color(0xFFFF5722)
                          : const Color(0xFF94A3B8),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 8 * widget.scale),

          Text(
            '상태 확인, 그리퍼 및 테스트 기능',
            style: TextStyle(
              fontSize: 30 * widget.scale,
              color: const Color(0xDD000000),
            ),
          ),
          SizedBox(height: 10 * widget.scale),

          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 그리퍼
                  _buildSectionHeader(
                    '그리퍼',
                    Icons.precision_manufacturing,
                    const Color(0xFF4CAF50),
                  ),
                  _buildButtonGrid([all[16], all[17]]),

                  // 매크로 (관리자 모드에서만 표시)
                  if (_isAdminMode) ...[
                    _buildSectionHeader(
                      '매크로 (테스트)',
                      Icons.repeat,
                      const Color(0xFFFF5722),
                    ),
                    _buildButtonGrid([all[5], all[6], all[7]]),
                  ],

                  // 그립 테스트
                  _buildSectionHeader(
                    '그립 테스트',
                    Icons.precision_manufacturing,
                    const Color(0xFF00897B),
                  ),
                  _buildButtonGrid([
                    for (int i = 19; i < all.length; i++) all[i],
                  ]),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
