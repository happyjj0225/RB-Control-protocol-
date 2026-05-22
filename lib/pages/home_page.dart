import 'dart:async';
import 'package:flutter/material.dart';
import '../widgets/status_panel.dart';
import '../widgets/slot_grid.dart';
import '../widgets/move_confirmation_dialog.dart';
import '../models/basket_state.dart';
import '../models/fryer_state.dart';
import '../models/complete_tray_state.dart';
import '../config/menu_config.dart';
import '../services/tcp_service.dart';
import '../services/config_service.dart';
import '../services/sound_service.dart';
import '../services/macro_service.dart';
import '../services/production_data_service.dart';
import '../services/log_service.dart';
import '../services/bridge_service.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();

  // SettingsPage에서 접근하기 위한 static 메서드 (같은 위젯 트리 내에서만 동작)
  static _HomePageState? of(BuildContext context) {
    return context.findAncestorStateOfType<_HomePageState>();
  }

  // IndexedStack 형제 위젯에서 접근하기 위한 static 인스턴스
  static _HomePageState? instance;
}

class _HomePageState extends State<HomePage> {
  // 타겟 해상도 상수
  static const double targetWidth = 2560.0;
  static const double targetHeight = 1600.0;

  // 바스켓 상태 관리
  final List<BasketState> _basketStates = List.generate(
    6,
    (index) => BasketState(basketNumber: index + 1),
  );

  // 완료 트레이 상태 관리
  final List<CompleteTrayState> _completeTrayStates = List.generate(
    2,
    (index) => CompleteTrayState(trayNumber: index + 1),
  );

  // 최근 토출된 바스켓 정보 추적 (OUT_1_ON, OUT_2_ON 수신 시 사용)
  MenuConfig? _lastOutputMenu; // 최근 토출된 메뉴
  String? _lastOutputSauce; // 최근 토출된 소스
  int? _lastOutputTrayIndex; // 최근 OUT_X_ON이 가리킨 트레이 인덱스 (0 또는 1)
  bool _lastOutputShakingCompleted = false; // 최근 토출된 바스켓 흔들기 완료 여부
  bool _lastOutputShapingCompleted = false; // 최근 토출된 바스켓 성형 완료 여부

  // 수동 조리 튀김기 상태
  FryerState _manualFryerState = FryerState();
  Timer? _timer;
  bool _shouldShowMoveDialog = false;
  bool _isCheckingMoveCommand = false; // MOVE 명령어 체크 중 플래그 (중복 방지)
  bool _hasShownMoveDialog = false; // 팝업이 이미 표시되었는지 추적
  bool _isDialogOpen = false; // 팝업이 현재 열려있는지 추적
  int _preFryPopupDelay = 0; // 초벌 30초 메뉴: 팝업 딜레이 카운터 (초)
  bool _isDelayedPopup = false; // 딜레이된 팝업인지 여부 (초벌 30초 메뉴)
  bool _preFryDelayDone = false; // 30초 딜레이가 이미 완료되었는지 (바스켓1 대기용)
  bool _isEmergencyStopped = false; // 비상정지 중 여부 (초벌 팝업 차단용)

  // AI 모드: 바스켓 수에 따른 자동 생산량 전환 플래그
  bool _aiAutoProduction = false;

  // Bridge 상태 전송 카운터 (3초마다)
  int _bridgeStatusTick = 0;

  // 성형 억제된 바스켓 추적 (억제 해제 시 성형 재시도용)
  final Set<int> _shapingSuppressedBaskets = {};

  // AI 스케줄러: 선행 SHAKE 실행된 바스켓 추적 (정상 트리거 시 중복 방지)
  final Set<int> _aiEarlyShakeBaskets = {};

  // 매크로 관련 변수 (공통)
  Timer? _macroTimer;
  bool _isMacroRunning = false;
  DateTime? _macroStartTime;
  MenuConfig? _honeyMenu; // 순살 허니 메뉴
  MenuConfig? _ganjangMenu; // 콤보 허니 메뉴 (매크로 기본)
  MenuConfig? _testMenu; // 테스트+180초 메뉴

  // 순차 메뉴 매크로
  List<MenuConfig> _sequentialMenus = []; // 테스트 제외한 메뉴 목록
  int _sequentialMenuIndex = 0; // 다음에 넣을 메뉴 인덱스

  // 커스텀/테스트 매크로 (고정 메뉴 순서 + N사이클)
  List<String> _customMacroMenuNames = [];
  int _customMacroIndex = 0;
  int _customMacroTotalCount = 0; // 전체 투입 횟수 (메뉴수 * 사이클수)
  Timer? _customMacroDelayTimer; // 5초 딜레이 타이머
  String _customMacroLabel = '커스텀 매크로'; // 디버그 출력용 라벨

  // 모든 바스켓(조리+초벌)이 비어있는지 확인 (그리퍼 테스트 조건)
  bool get isAllBasketsEmpty {
    for (final b in _basketStates) {
      if (!b.isEmpty) return false;
    }
    if (_manualFryerState.selectedMenu != null) return false;
    return true;
  }

  // TCP 통신 서비스 (싱글톤 사용)
  final TcpService _tcpService = TcpService.instance;
  final MacroService _macroService = MacroService.instance;
  StreamSubscription<String>? _serverSubscription;
  StreamSubscription<int>? _queueUpdateSubscription;
  StreamSubscription<String>? _robotCommandSubscription;
  StreamSubscription<String>? _robotFeedbackSubscription;
  StreamSubscription<String>? _commandSentSubscription;
  StreamSubscription<void>? _resetBasket1UnavailableSubscription;
  StreamSubscription<void>? _emergencyStopSubscription;
  StreamSubscription<void>? _collisionClearedSubscription;
  StreamSubscription<void>? _gripErrorSubscription;
  StreamSubscription<String>? _outOffSubscription;
  bool _isGripErrorDialogShowing = false;

  /// 비상정지 해제 (복구 다이얼로그 닫힐 때 호출)
  void clearEmergencyStop() {
    _isEmergencyStopped = false;
    final queueLen = _tcpService.queueLength;
    final queueCmds = _tcpService.queueCommands;
    debugPrint('═══════════════════════════════════════════════════════');
    debugPrint('[복구완료] 비상정지 플래그 해제 (다이얼로그 닫힘)');
    debugPrint('  - 현재 큐: $queueLen개 $queueCmds');
    debugPrint('  - 큐 재개: 쌓인 명령어 전송 시작');
    debugPrint('═══════════════════════════════════════════════════════');
    // 큐 일시정지 해제 → 비상정지 중 쌓인 명령어 전송 시작
    _tcpService.resumeQueue();
    _checkAndAddMoveCommand();
  }

  /// "마지막 명령 재수행" 같은 강제 재시작 계열 액션에서
  /// 완료 트레이 상태를 로봇에 전송 (비상정지 복구 후 동기화용)
  void sendTrayStatusToRobot() {
    // 물리 매핑: 1번 트레이 = OUT_2_ON, 2번 트레이 = OUT_1_ON
    final tray1Filled = !_completeTrayStates[0].isEmpty;
    final tray2Filled = !_completeTrayStates[1].isEmpty;
    // INIT 에코(OUT_X_ON)가 와도 트레이를 덮어쓰지 않도록 클리어
    _lastOutputMenu = null;
    _lastOutputSauce = null;
    debugPrint(
      '[INIT] 완료트레이 상태: 1번=${tray1Filled ? "차있음" : "비어있음"}, 2번=${tray2Filled ? "차있음" : "비어있음"} (_lastOutputMenu 클리어)',
    );
    _tcpService.sendTrayStatus(
      tray1Filled: tray2Filled,
      tray2Filled: tray1Filled,
    );
  }

  /// 에러 복구(충돌/비상정지) 완료 후 호출.
  /// 로봇이 동작 중간에 끊겼으므로 바스켓의 물리 액션 관련 플래그를 강제 해제.
  /// (isShaping/isShaking/isMoving/isOutputting 등은 *_END 수신으로만 해제되는데,
  ///  에러로 *_END가 오지 않아 상태가 고착되는 것을 방지)
  /// 조리 진행도(isCooking, preFry, 타이머, 메뉴, 오버쿡)는 유지해야 하므로 건드리지 않음.
  void resetTransientActionsForRecovery() {
    setState(() {
      for (int i = 0; i < _basketStates.length; i++) {
        _basketStates[i] = _basketStates[i].copyWith(
          isShaping: false,
          isShaking: false,
          isMoving: false,
          isOutputting: false,
          isInitializing: false,
          isCleaning: false,
          isArrivingSoon: false,
          isWaiting: false,
          clearPendingMoveTo: true,
        );
      }
      _shouldShowMoveDialog = false;
      _hasShownMoveDialog = false;
      _isDialogOpen = false;
    });
    debugPrint(
      '🔧 에러 복구 완료 → 바스켓 물리 액션 플래그 리셋 (isShaping/isShaking/isMoving/isOutputting 등)',
    );
  }

  /// UI의 진행중/예약 메시지를 즉시 정리한다.
  /// - MOVE는 반드시 처음부터 이동해야 하므로 이동/예약 관련 상태를 강제 리셋한다.
  void clearInProgressUiForReexecute({String? command}) {
    final upper = (command ?? '').toUpperCase().trim();

    setState(() {
      // 1) 이동 예약/도착예정/대기중은 전부 제거 (상태 메시지 즉시 사라져야 함)
      for (int i = 0; i < _basketStates.length; i++) {
        _basketStates[i] = _basketStates[i].copyWith(
          clearPendingMoveTo: true,
          isWaiting: false,
          isArrivingSoon: false,
        );
      }

      // 2) MOVE 재수행이면 "처음부터 이동" 보장: 이동 관련 플래그 강제 해제
      if (upper.startsWith('MOVE_')) {
        for (int i = 0; i < _basketStates.length; i++) {
          _basketStates[i] = _basketStates[i].copyWith(
            isMoving: false,
            isUnavailable: false,
          );
        }
        // MOVE 다이얼로그도 강제 초기화 (재수행 시점에 남아있으면 혼란)
        _shouldShowMoveDialog = false;
        _hasShownMoveDialog = false;
        _isDialogOpen = false;
        _preFryPopupDelay = 0;
        _preFryDelayDone = false;
      }
    });
  }

  // 후라이드/양념 소스인 경우 SHAPING2_ 명령어 사용 (성형 타입 2)
  String _getShapingCommand(int basketIndex) {
    if (basketIndex >= 0 && basketIndex < _basketStates.length) {
      final menu = _basketStates[basketIndex].selectedMenu;
      if (menu != null && menu.name.contains('후라이드/양념')) {
        return 'SHAPING2_$basketIndex';
      }
    }
    return 'SHAPING_$basketIndex';
  }

  @override
  void initState() {
    super.initState();
    HomePage.instance = this;
    // 복구 완료 시 완료 트레이 INIT 전송 콜백 등록
    _tcpService.setTrayInitCallback(sendTrayStatusToRobot);
    // 먼저 메뉴 설정을 로드한 후 타이머 시작 (shakeTimePercent 등 전역 설정 적용)
    _initializeAndStartTimer();
    // TCP 초기화를 더 지연시켜 UI가 완전히 렌더링된 후 처리
    Future.delayed(const Duration(milliseconds: 500), () {
      _initializeTcp();
    });
    // MacroService에 토글 콜백 등록
    _macroService.registerToggleCallback(toggleMacro);
    _macroService.registerTestToggleCallback(toggleTestMacro);
    _macroService.registerSequentialToggleCallback(toggleSequentialMacro);
    _macroService.registerCustomToggleCallback(toggleCustomMacro);
  }

  Future<void> _initializeAndStartTimer() async {
    // 메뉴 설정 먼저 로드 (shakeTimePercent, overcookTimePercent 등 전역 설정 적용)
    await ConfigService.loadMenuConfig();
    debugPrint(
      '✅ 메뉴 설정 로드 완료: shakeTimePercent=${ConfigService.getGlobalShakeTimePercent()}%',
    );
    // 순살 허니 메뉴 찾기
    await _loadHoneyMenu();
    // 설정 로드 후 타이머 시작
    _startTimer();
  }

  Future<void> _initializeTcp() async {
    // 서버 메시지 수신 스트림 구독 (비동기, 블로킹 없음)
    _serverSubscription = _tcpService.serverStream.listen((data) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      final originalData = data.trim();

      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('[$timestamp] 📥 서버로부터 명령어 수신');
      debugPrint('  포트: 6601 (서버)');
      debugPrint('  원본 메시지: "$originalData"');
      debugPrint('  현재 RUNNING 상태: ${_tcpService.isRunning}');
      debugPrint('═══════════════════════════════════════════════════════');

      // 여러 줄로 나뉘어진 메시지 처리 (각 줄을 개별적으로 처리)
      final lines = originalData.split('\n');
      for (var line in lines) {
        final trimmedLine = line.trim();
        if (trimmedLine.isEmpty) continue;

        // TcpService에서 명령어 토큰 단위로 이미 분리해서 내려오므로 그대로 처리
        _processServerCommand(trimmedLine, timestamp);
      }
    });

    // OUT_1_OFF / OUT_2_OFF는 일반 서버 명령 처리와 분리해서 전용 스트림으로 처리
    _outOffSubscription = _tcpService.outOffStream.listen((msg) {
      final upper = msg.toUpperCase();
      if (upper.contains('OUT_1_OFF')) {
        // OUT_1_OFF: 로봇에서 1번 신호를 보내지만 실제로는 2번 완료트레이 비활성화 (로봇 신호 반대)
        setState(() {
          _completeTrayStates[1] = CompleteTrayState(trayNumber: 2);
        });
      } else if (upper.contains('OUT_2_OFF')) {
        // OUT_2_OFF: 로봇에서 2번 신호를 보내지만 실제로는 1번 완료트레이 비활성화 (로봇 신호 반대)
        setState(() {
          _completeTrayStates[0] = CompleteTrayState(trayNumber: 1);
        });
      }
    });

    // 큐 업데이트 수신 (UI 갱신용)
    _queueUpdateSubscription = _tcpService.queueUpdateStream.listen((
      queueLength,
    ) {
      // OUTPUT_0 관련 명령어가 큐에 추가되었는지 확인 (레시피 모드 포함)
      final queueCommands = _tcpService.queueCommands;
      final hasOutput0 =
          queueCommands.contains('OUTPUT_0') ||
          queueCommands.contains('E_OUTPUT_0');
      if (hasOutput0) {
        // 1번 바스켓의 이동 예정 상태 제거
        if (_basketStates[0].pendingMoveTo != null) {
          setState(() {
            final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
            _basketStates[0] = _basketStates[0].copyWith(
              clearPendingMoveTo: true,
              isWaiting: false,
              isArrivingSoon: false,
            );
            // MOVE 명령어 제거
            _tcpService.removeAllMoveCommands();
            // 목적지 바스켓의 예약 상태 해제
            if (currentPendingMoveTo != null &&
                currentPendingMoveTo >= 2 &&
                currentPendingMoveTo <= 6) {
              final targetBasketIndex = currentPendingMoveTo - 1;
              _basketStates[targetBasketIndex] =
                  _basketStates[targetBasketIndex].copyWith(
                    isWaiting: false,
                    isArrivingSoon: false,
                  );
            }
            // 모든 바스켓의 예약 상태 초기화
            for (int j = 1; j < _basketStates.length; j++) {
              _basketStates[j] = _basketStates[j].copyWith(
                isWaiting: false,
                isArrivingSoon: false,
              );
            }
          });
          debugPrint(
            '  - 큐 업데이트 감지: OUTPUT_0 관련 명령어 추가 확인, 1번 바스켓 "X번으로 이동 예정" 상태 메시지 제거, MOVE 명령어 제거',
          );
        }
      }

      setState(() {
        // 큐 길이 변경 시 UI 업데이트
      });
    });

    // 로봇 명령어 포트로부터 수신 (Python 프로젝트처럼)
    _robotCommandSubscription = _tcpService.commandStream.listen((message) {
      // RobotMode() 로그는 출력하지 않음 (스팸 방지)
      if (!message.contains('RobotMode()')) {
        debugPrint('[TCP 로봇 명령어 포트 29999 수신] $message');
      }
    });

    // 로봇 피드백 포트로부터 수신 (Python 프로젝트처럼)
    _robotFeedbackSubscription = _tcpService.feedbackStream.listen((message) {
      debugPrint('[TCP 로봇 피드백 포트 30004 수신] $message');
    });

    // 전송된 명령어 이벤트 수신
    _commandSentSubscription = _tcpService.commandSentStream.listen((command) {
      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('[명령어 전송 완료]');
      debugPrint('  명령어: $command');
      debugPrint('  현재 RUNNING 상태: ${_tcpService.isRunning}');
      debugPrint('  큐에 남은 명령어: ${_tcpService.queueLength}개');
      debugPrint('═══════════════════════════════════════════════════════');
    });

    // 복구 이벤트 수신: 바스켓1 상태 해제 + 모든 바스켓 타이머 복원
    _resetBasket1UnavailableSubscription = _tcpService
        .resetBasket1UnavailableStream
        .listen((_) {
          setState(() {
            final pendingMoveTo = _basketStates[0].pendingMoveTo;

            // MOVE의 MOTION_END인지 확인 (이전 명령의 MOTION_END가 남아있을 수 있음)
            final lastCmd = (_tcpService.lastWorkCommandBeforeCollision ?? '')
                .toUpperCase();
            final isMoveMotionEnd =
                _tcpService.lastCommandMotionEndReceived &&
                pendingMoveTo != null &&
                lastCmd.startsWith('MOVE_');
            if (isMoveMotionEnd) {
              // MOVE_MOTION_END 이후 복구: 메뉴는 이미 목적지에 전달됨 → 1번 바스켓 완전 초기화
              _basketStates[0] = BasketState(
                basketNumber: 1,
                pendingMoveTo: null,
                isMoving: false,
                isUnavailable: false,
              );
              debugPrint(
                '[복구] 1번 바스켓 사용불가 해제 (MOTION_END 이후, 메뉴는 ${pendingMoveTo}번에 도착 완료)',
              );
            } else {
              // MOTION_END 이전 복구: 메뉴 아직 1번에 있음 → 목적지 예약 상태 복원
              if (pendingMoveTo != null &&
                  pendingMoveTo >= 2 &&
                  pendingMoveTo <= 6) {
                final targetIdx = pendingMoveTo - 1;
                _basketStates[targetIdx] = _basketStates[targetIdx].copyWith(
                  isArrivingSoon: false,
                  isWaiting: true,
                );
                debugPrint('[복구] ${pendingMoveTo}번 바스켓 곧 도착 예정 → 예약됨으로 복원');
              }

              _basketStates[0] = _basketStates[0].copyWith(
                isUnavailable: false,
                isMoving: false,
              );
              debugPrint('[복구] 1번 바스켓 이동중/사용불가 해제 (MOTION_END 이전)');
            }

            // 모든 바스켓 타이머 복원 + 중단 표시 해제
            for (int i = 0; i < _basketStates.length; i++) {
              final basket = _basketStates[i];
              if (basket.isStopped) {
                _basketStates[i] = _basketStates[i].copyWith(isStopped: false);
                debugPrint('[복구] ${i + 1}번 바스켓 중단 표시 해제');
              }
              if (basket.selectedMenu != null &&
                  !basket.isCooking &&
                  basket.cookRemainingTime > 0 &&
                  !basket.isOvercooking) {
                _basketStates[i] = _basketStates[i].copyWith(isCooking: true);
                debugPrint(
                  '[복구] ${i + 1}번 바스켓 타이머 복원 (남은시간: ${basket.cookRemainingTime}초)',
                );
              }
            }
          });
        });

    // 비상정지/충돌 감지: 동작 중인 바스켓에 중단 표시
    _emergencyStopSubscription = _tcpService.emergencyStopStream.listen((_) {
      setState(() {
        _isEmergencyStopped = true;
        for (int i = 0; i < _basketStates.length; i++) {
          final basket = _basketStates[i];
          if (basket.isShaking ||
              basket.isShaping ||
              basket.isOutputting ||
              basket.isMoving ||
              basket.isCleaning ||
              basket.isInitializing) {
            _basketStates[i] = basket.copyWith(isStopped: true);
            debugPrint('[비상정지] ${i + 1}번 바스켓 동작 중단 표시');
          }
        }
        // 1번 바스켓이 로봇팔 복귀 중(isUnavailable)이면 해제
        // (MOVE_MOTION_END 이후 비상정지 → 로봇 멈춤, 수동 복구 필요)
        if (_basketStates[0].isUnavailable && _basketStates[0].isEmpty) {
          _basketStates[0] = BasketState(basketNumber: 1);
          debugPrint('[비상정지] 1번 바스켓: 로봇팔 복귀 중 비상정지 → 사용불가 해제');
        }
        // pendingMoveTo 유지 (아직 이동 전이면 타겟 보존)
        if (_basketStates[0].pendingMoveTo != null) {
          debugPrint(
            '[비상정지] MOVE 예약 유지: ${_basketStates[0].pendingMoveTo}번 바스켓',
          );
        }
      });
      // 큐 일시정지 (명령어는 계속 쌓이지만 전송은 복구 후)
      _tcpService.pauseQueue();
    });

    // 충돌/비상정지 복구 완료 시 MOVE 재체크
    // 주의: _isEmergencyStopped는 여기서 해제하지 않음
    // → 복구 다이얼로그에서 사용자가 최종 버튼을 누른 후 clearEmergencyStop()으로 해제
    _collisionClearedSubscription = _tcpService.collisionClearedStream.listen((
      _,
    ) {
      debugPrint('[복구] 충돌/비상정지 복구 감지 (다이얼로그 확인 대기 중 - 명령어 추가 차단 유지)');
    });

    // 그리퍼 에러 감지: 팝업 표시
    _gripErrorSubscription = _tcpService.gripErrorStream.listen((_) {
      debugPrint('[그리퍼 에러] GRIP_ERROR 수신 → 복구 팝업 표시');
      setState(() {
        for (int i = 0; i < _basketStates.length; i++) {
          final basket = _basketStates[i];
          if (basket.isShaking ||
              basket.isShaping ||
              basket.isOutputting ||
              basket.isMoving ||
              basket.isCleaning ||
              basket.isInitializing) {
            _basketStates[i] = basket.copyWith(isStopped: true);
            debugPrint('[그리퍼 에러] ${i + 1}번 바스켓 동작 중단 표시');
          }
        }
      });
      _showGripErrorDialog();
    });

    // 6601 서버 연결은 스크립트 실행 후에만 시도
    // (스크립트 실행 전에는 6601 포트가 리스닝하지 않음)
    debugPrint('ℹ️ 6601 서버 연결은 스크립트 실행 후 자동 연결됩니다.');

    // 로봇 연결 시도 (Python 프로젝트처럼 실제 로봇과 통신)
    Future.delayed(const Duration(seconds: 2), () async {
      try {
        final robotConnected = await _tcpService.connectToRobot();
        if (robotConnected) {
          debugPrint('✅ 로봇 명령어 포트 연결 성공');

          // 연결 후 초기화 명령어 자동 전송 (로봇이 응답하도록)
          await Future.delayed(const Duration(milliseconds: 500));

          // 1. Dashboard 연결 해제
          debugPrint('🔌 Dashboard 연결 해제 시도...');
          await _tcpService.closeDashboard();
          await Future.delayed(const Duration(milliseconds: 500));

          // 2. TCP 모드 활성화 (RequestControl)
          debugPrint('🔄 TCP 모드 활성화 시도...');
          await _tcpService.requestControl();
          await Future.delayed(const Duration(milliseconds: 500));

          // 3. 로봇 활성화
          debugPrint('⚡ 로봇 활성화 시도...');
          await _tcpService.enableRobot();
          await Future.delayed(const Duration(milliseconds: 500));

          // 4. 스크립트 정지 (프로그램 초기 상태를 STOP으로 설정)
          debugPrint('🛑 스크립트 정지 시도...');
          await _tcpService.stopScript();
        } else {
          debugPrint('❌ 로봇 명령어 포트 연결 실패');
        }
      } catch (e) {
        debugPrint('❌ 로봇 연결 중 오류: $e');
      }
    });
  }

  // NOTE: 서버 메시지의 "붙어서 오는 명령어" 분해는 TcpService에서 처리함.

  /// 개별 서버 명령어 처리
  void _processServerCommand(String trimmedLine, String timestamp) {
    final upperLine = trimmedLine.toUpperCase();

    // OUT_X_OFF는 로그 출력하지 않음 (너무 많이 찍힘)
    final isOutOffCommand =
        upperLine.contains('OUT_1_OFF') ||
        upperLine.contains('OUT_2_OFF') ||
        upperLine.contains('OUT 1 OFF') ||
        upperLine.contains('OUT 2 OFF');

    if (!isOutOffCommand) {
      debugPrint(
        '[$timestamp] 📋 명령어 라인 처리: "$trimmedLine" (대문자: "$upperLine")',
      );

      // Bridge 중계서버로 이벤트 전송
      final now = DateTime.now();
      int? basketIdx;
      final idxMatch = RegExp(r'(\d+)$').firstMatch(trimmedLine);
      if (idxMatch != null) basketIdx = int.tryParse(idxMatch.group(1) ?? '');
      String? menuName;
      if (basketIdx != null &&
          basketIdx >= 0 &&
          basketIdx < _basketStates.length) {
        menuName = _basketStates[basketIdx].selectedMenu?.name;
      }
      BridgeService.instance.sendEvent(
        eventId: '${now.millisecondsSinceEpoch}_$trimmedLine',
        timestamp: now.toIso8601String(),
        eventType: trimmedLine,
        basketIndex: basketIdx,
        menuName: menuName,
      );
    }

    // RUNNING 상태 확인 및 업데이트
    if (upperLine.contains('MOVE_START') || upperLine.contains('MOVE START')) {
      // MOVE_START_X 명령어: RUNNING 상태 확인 (이미 명령어 전송 직후 true로 설정됨)
      // 명령어 전송 직후 _isRunning = true로 설정되므로, START 수신 시에는 상태 확인만
      if (!_tcpService.isRunning) {
        debugPrint(
          '[$timestamp] ⚠️  MOVE_START 수신 시 RUNNING 상태가 false임 (명령어 전송 직후 true로 설정되어야 함)',
        );
        _tcpService.setRunningState(true);
      }

      // MOVE_START_X에서 목적지 바스켓 번호 추출 (X는 0~5, 바스켓 번호는 X+1)
      int? targetBasketNumber;
      int? targetBasketIndexForCommand; // MOVE_X 명령어에서 사용하는 인덱스 (0~5)
      final moveStartMatch = RegExp(
        r'MOVE_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (moveStartMatch != null) {
        final basketIndex = int.tryParse(moveStartMatch.group(1) ?? '');
        if (basketIndex != null) {
          targetBasketIndexForCommand = basketIndex; // 0~5 인덱스
          targetBasketNumber = basketIndex + 1; // 인덱스 0~5를 바스켓 번호 1~6으로 변환
        }
      }

      // MOVE_START를 받으면 큐에서 해당 MOVE 명령어 확실하게 제거
      if (targetBasketIndexForCommand != null) {
        _tcpService.removeMoveCommand(targetBasketIndexForCommand);
      }

      // 1번 바스켓에 이동 예정 정보 설정 및 목적지 바스켓 예약 상태 설정
      if (targetBasketNumber != null &&
          targetBasketNumber >= 2 &&
          targetBasketNumber <= 6) {
        final targetBasketIndex = targetBasketNumber - 1;
        setState(() {
          // 모든 바스켓의 예약 상태 초기화 (2~6번 바스켓)
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }

          // 1번 바스켓에 이동 예정 정보 설정
          _basketStates[0] = _basketStates[0].copyWith(
            pendingMoveTo: targetBasketNumber,
          );
          // 목적지 바스켓만 예약 상태로 설정 (예약되어 있다는 의미)
          _basketStates[targetBasketIndex] = _basketStates[targetBasketIndex]
              .copyWith(isWaiting: true);
        });
        debugPrint(
          '[$timestamp] 🔴 MOVE_START 명령어 수신: $targetBasketNumber번 바스켓으로 이동 예정',
        );
        // 이동 시작 음성 재생 (파이썬 프로젝트와 동일, 2~6번 바스켓만)
        if (targetBasketNumber >= 2 && targetBasketNumber <= 6) {
          SoundService.instance.playMoveStart(targetBasketNumber);
        }
        debugPrint('  - $targetBasketNumber번 바스켓: 예약 상태로 설정');
      } else {
        debugPrint('[$timestamp] 🔴 MOVE_START 명령어 수신 (목적지 바스켓 번호 파싱 실패)');
      }

      debugPrint(
        '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
      );
      debugPrint('  - 명령어 전송 중단 (큐에 추가만 가능, 전송 불가)');
      debugPrint('  - 큐에 대기 중인 명령어: ${_tcpService.queueLength}개');
      // 처리 중 상태도 해제 (MOVE_START를 받았으므로 명령어 처리가 시작됨)
      _tcpService.setProcessingState(false);
    } else if (upperLine.contains('INPUT_START') ||
        upperLine.contains('INPUT START')) {
      // INPUT_START_X 명령어: RUNNING 상태 확인 (이미 명령어 전송 직후 true로 설정됨)
      // 명령어 전송 직후 _isRunning = true로 설정되므로, START 수신 시에는 상태 확인만
      if (!_tcpService.isRunning) {
        debugPrint(
          '[$timestamp] ⚠️  INPUT_START 수신 시 RUNNING 상태가 false임 (명령어 전송 직후 true로 설정되어야 함)',
        );
        _tcpService.setRunningState(true);
      }

      // INPUT_START_X에서 슬롯 번호 추출
      int? basketIndex;
      final inputStartMatch = RegExp(
        r'INPUT_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (inputStartMatch != null) {
        final index = int.tryParse(inputStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      // INPUT 명령어의 재전송 중단 및 큐에서 제거 (파이썬 프로젝트와 동일)
      if (basketIndex != null) {
        _tcpService.removeInputCommand(basketIndex);
      }

      debugPrint('[$timestamp] 🔴 INPUT_START 명령어 수신');
      debugPrint(
        '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
      );
      debugPrint('  - 명령어 전송 중단 (큐에 추가만 가능, 전송 불가)');
      debugPrint('  - 큐에 대기 중인 명령어: ${_tcpService.queueLength}개');
      // 처리 중 상태도 해제 (INPUT_START를 받았으므로 명령어 처리가 시작됨)
      _tcpService.setProcessingState(false);
    } else if (upperLine.contains('INPUT_END') ||
        upperLine.contains('INPUT END')) {
      // INPUT_END_X 명령어: 1번 바스켓 채우기 + RUNNING 해제
      // START가 누락될 수 있으므로 END에서 pending도 정리
      final inputEndMatch = RegExp(
        r'INPUT_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final inputIdx = inputEndMatch != null
          ? int.tryParse(inputEndMatch.group(1)!)
          : null;
      if (inputIdx != null) {
        _tcpService.removeInputCommand(inputIdx);
      } else {
        // 바스켓 번호 파싱 실패 시 INPUT_ prefix로 pending 정리
        _tcpService.clearPendingByPrefix('INPUT_');
      }

      final queueLengthBefore = _tcpService.queueLength;
      _tcpService.setRunningState(false);
      debugPrint('[$timestamp] 📥 INPUT_END 명령어 수신: "$trimmedLine"');
      debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
      debugPrint('  - 1번 바스켓 채우기 처리 시작');
      debugPrint('  - 명령어 전송 재개 가능');
      debugPrint('  - 큐에 대기 중인 명령어: $queueLengthBefore개');
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();
      debugPrint('  - 큐 처리 재개 중...');
      // 큐 처리 재개
      _tcpService.processQueue();
      debugPrint('  - 큐 처리 재개 완료');
      // 1번 바스켓 채우기
      _handleInputEnd();
    } else if (upperLine.contains('MOVE_MOTION_START') ||
        upperLine.contains('MOVE MOTION START')) {
      // MOVE_MOTION_START 명령어: 1번 바스켓 이동중, 목적지 바스켓 곧 도착 예정
      final pendingMoveTo = _basketStates[0].pendingMoveTo;
      if (pendingMoveTo != null && pendingMoveTo >= 2 && pendingMoveTo <= 6) {
        final targetBasketIndex = pendingMoveTo - 1;
        setState(() {
          // 모든 바스켓의 예약 상태 초기화 (2~6번 바스켓)
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }

          // 1번 바스켓을 이동중 상태로 설정하고 조리 타이머 중지
          _basketStates[0] = _basketStates[0].copyWith(
            isMoving: true,
            isStopped: false,
            isCooking: false, // 조리 타이머 중지
            isPreFrying: false, // 초벌 타이머도 중지
            isShaking: false, // 흔들기 타이머도 중지
            isShaping: false, // 성형 타이머도 중지
            // 메뉴와 시간 정보는 유지 (이동 후 목적지 바스켓으로 전달하기 위해)
          );
          // 목적지 바스켓을 곧 도착 예정 상태로 설정 (메뉴는 아직 없음)
          _basketStates[targetBasketIndex] = _basketStates[targetBasketIndex]
              .copyWith(isArrivingSoon: true, isWaiting: false);
        });
        debugPrint('[$timestamp] 🚚 MOVE_MOTION_START 명령어 수신');
        debugPrint('  - 1번 바스켓: 이동중 상태로 변경 (조리 타이머 중지)');
        debugPrint('  - $pendingMoveTo번 바스켓: 곧 도착 예정 상태로 변경');
      } else {
        debugPrint('[$timestamp] ⚠️  MOVE_MOTION_START 수신했지만 이동 예정 정보가 없음');
        debugPrint('  - pendingMoveTo: $pendingMoveTo');
      }
    } else if (upperLine.contains('MOVE_MOTION_END') ||
        upperLine.contains('MOVE MOTION END')) {
      // MOVE_MOTION_END 명령어: 물리적 배치 완료 → 메뉴 전달 + 1번 바스켓 사용불가 (로봇팔 돌아오는 중)
      final pendingMoveTo = _basketStates[0].pendingMoveTo;
      if (pendingMoveTo != null && pendingMoveTo >= 2 && pendingMoveTo <= 6) {
        final targetBasketIndex = pendingMoveTo - 1;
        // 1번 바스켓의 메뉴 정보를 저장
        final menuFromBasket1 = _basketStates[0].selectedMenu;
        final cookTimeFromBasket1 = _basketStates[0].cookRemainingTime;
        final isOvercookingFromBasket1 = _basketStates[0].isOvercooking;
        final overcookTimeFromBasket1 = _basketStates[0].overcookTime;
        final hasShakingCompletedFromBasket1 =
            _basketStates[0].hasShakingCompleted;
        final hasShapingCompletedFromBasket1 =
            _basketStates[0].hasShapingCompleted;

        setState(() {
          // 목적지 바스켓에 메뉴 전달
          if (menuFromBasket1 != null) {
            _basketStates[targetBasketIndex] = BasketState(
              basketNumber: pendingMoveTo,
              selectedMenu: menuFromBasket1,
              isPreFrying: false,
              isCooking: true,
              cookRemainingTime: cookTimeFromBasket1,
              isOvercooking: isOvercookingFromBasket1,
              overcookTime: overcookTimeFromBasket1,
              hasShakingCompleted: hasShakingCompletedFromBasket1,
              hasShapingCompleted: hasShapingCompletedFromBasket1,
              isMoving: false,
              isArrivingSoon: false,
            );
          }

          // 1번 바스켓: 메뉴 비우고 사용불가 (로봇팔 돌아오는 중)
          // pendingMoveTo 유지 → slot_card에서 "바스켓 돌아오는 중" 표시
          _basketStates[0] = BasketState(
            basketNumber: 1,
            isMoving: false,
            isUnavailable: true,
            pendingMoveTo: pendingMoveTo,
          );
        });

        // SHAKE, SHAPING 명령어를 목적지 바스켓 번호로 마이그레이션
        final queueCommands = _tcpService.queueCommands;
        const sourceBasketIndex = 0;

        if (queueCommands.contains('SHAKE_$sourceBasketIndex')) {
          _tcpService.removeShakeCommand(sourceBasketIndex);
          if (!queueCommands.contains('SHAKE_$targetBasketIndex')) {
            _tcpService.sendMessage('SHAKE_$targetBasketIndex');
            debugPrint(
              '[$timestamp] 🔄 SHAKE 명령어 번호 변경: SHAKE_$sourceBasketIndex → SHAKE_$targetBasketIndex',
            );
          }
        }

        final sourceShaping = 'SHAPING_$sourceBasketIndex';
        final sourceShaping2 = 'SHAPING2_$sourceBasketIndex';
        if (queueCommands.contains(sourceShaping) ||
            queueCommands.contains(sourceShaping2)) {
          final isType2 = queueCommands.contains(sourceShaping2);
          _tcpService.removeShapingCommand(sourceBasketIndex);
          final targetShaping = isType2
              ? 'SHAPING2_$targetBasketIndex'
              : 'SHAPING_$targetBasketIndex';
          if (!queueCommands.contains(targetShaping)) {
            _tcpService.sendMessage(targetShaping);
            debugPrint(
              '[$timestamp] 🔄 SHAPING 명령어 번호 변경: ${isType2 ? sourceShaping2 : sourceShaping} → $targetShaping',
            );
          }
        }

        debugPrint('[$timestamp] 📦 MOVE_MOTION_END 명령어 수신');
        debugPrint('  - $pendingMoveTo번 바스켓: 메뉴 도착 완료');
        debugPrint('  - 1번 바스켓: 사용불가 (로봇팔 돌아오는 중)');
      } else {
        debugPrint('[$timestamp] ⚠️  MOVE_MOTION_END 수신했지만 이동 예정 정보가 없음');
      }
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();
    } else if (upperLine.contains('MOVE_END') ||
        upperLine.contains('MOVE END')) {
      // MOVE_END 명령어: RUNNING 해제 + 1번 바스켓 사용불가 해제 (메뉴 전달은 MOTION_END에서 완료)
      final moveEndMatch = RegExp(
        r'MOVE_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final moveIdx = moveEndMatch != null
          ? int.tryParse(moveEndMatch.group(1)!)
          : null;
      if (moveIdx != null) {
        _tcpService.removeMoveCommand(moveIdx);
      } else {
        _tcpService.clearPendingByPrefix('MOVE_');
      }

      final queueLengthBefore = _tcpService.queueLength;
      _tcpService.setRunningState(false);

      final pendingMoveTo = _basketStates[0].pendingMoveTo;

      // 1번 바스켓 비어있음으로 초기화 (사용불가 해제)
      setState(() {
        _basketStates[0] = BasketState(
          basketNumber: 1,
          pendingMoveTo: null,
          isMoving: false,
          isUnavailable: false,
        );
      });

      if (pendingMoveTo != null && pendingMoveTo >= 2 && pendingMoveTo <= 6) {
        debugPrint('[$timestamp] 🟢 MOVE_END 명령어 수신');
        debugPrint('  - $pendingMoveTo번 바스켓: 메뉴 이미 도착 (MOTION_END에서 처리)');
        debugPrint('  - 1번 바스켓: 사용가능으로 복원');
      } else {
        debugPrint('[$timestamp] 🟢 MOVE_END 명령어 수신 (이동 예정 정보 없음)');
      }

      debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
      debugPrint('  - 큐에 대기 중인 명령어: $queueLengthBefore개');
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();

      // 1번 바스켓이 비어지는 순간: 초벌이 완료되어 있고 아직 이동하지 않았다면 팝업 표시
      if (!_isEmergencyStopped &&
          _preFryPopupDelay == 0 &&
          !_manualFryerState.isEmpty &&
          !_manualFryerState.isPreFrying &&
          _manualFryerState.selectedMenu != null &&
          _basketStates[0].isEmpty &&
          !_basketStates[0].isUnavailable &&
          !_hasShownMoveDialog) {
        _shouldShowMoveDialog = true;
        if (_preFryDelayDone) _isDelayedPopup = true;
        debugPrint('  - 초벌 완료 상태: 1번 바스켓이 비어지므로 팝업 표시 예정');
      }

      debugPrint('  - 큐 처리 재개 중...');
      _tcpService.processQueue();
      debugPrint('  - 큐 처리 재개 완료');
    } else if ((upperLine.contains('OUTPUT_START') ||
            upperLine.contains('OUTPUT START')) &&
        !upperLine.contains('E_OUTPUT_START')) {
      // OUTPUT_START_X 명령어: RUNNING 상태 활성화 + 해당 슬롯을 꺼내기중으로 표시
      // E_OUTPUT_START는 제외
      // 명령어 전송 직후 _isRunning = true로 설정되므로, START 수신 시에는 상태 확인만
      if (!_tcpService.isRunning) {
        debugPrint(
          '[$timestamp] ⚠️  OUTPUT_START 수신 시 RUNNING 상태가 false임 (명령어 전송 직후 true로 설정되어야 함)',
        );
        _tcpService.setRunningState(true);
      }

      int? basketIndex;
      final outputStartMatch = RegExp(
        r'OUTPUT_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (outputStartMatch != null) {
        final index = int.tryParse(outputStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex; // null 체크 후 로컬 변수로 사용

        // OUTPUT_START_5를 받으면 OUTPUT_5와 E_OUTPUT_5 모두 제거
        // (OUTPUT이 이미 실행 중이므로 E_OUTPUT은 더 이상 필요 없음)
        _tcpService.removeOutputCommand(index);

        // OUTPUT 명령어 수행 시 해당 바스켓의 CLEAN, SHAPING, SHAKE 명령어도 제거
        _tcpService.removeCleanCommand(index);
        _tcpService.removeShakeCommand(index);
        _tcpService.removeShapingCommand(index);

        // 출력 중인 바스켓으로 표시 (오버쿡 체크에서 이머전시 명령어 추가 방지)
        _tcpService.setBasketOutputting(index);

        setState(() {
          // START 메시지는 상태 메시지 표시 안 함 (MOTION_START에서 표시)
          _basketStates[index] = _basketStates[index].copyWith(
            isOutputting: false, // START에서는 상태 메시지 표시 안 함
            isCooking: false, // 해당 바스켓의 조리 타이머만 멈춤
            clearPendingMoveTo: true, // 꺼내기 중이면 이동 예정 정보 제거
            isWaiting: false,
            isArrivingSoon: false,
          );
        });
        debugPrint(
          '[$timestamp] 📤 OUTPUT_START 명령어 수신: ${index + 1}번 바스켓 꺼내기중',
        );
        // 꺼내기 시작 음성 재생 (파이썬 프로젝트와 동일)
        SoundService.instance.playOutputStart(index + 1);
        debugPrint(
          '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
        );
        debugPrint('  - ${index + 1}번 바스켓 조리 타이머 멈춤 (isCooking: false)');
      } else {
        debugPrint('[$timestamp] ⚠️  OUTPUT_START 명령어 수신 (바스켓 번호 파싱 실패)');
        debugPrint(
          '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
        );
      }

      // 처리 중 상태도 해제 (OUTPUT_START를 받았으므로 명령어 처리가 시작됨)
      _tcpService.setProcessingState(false);
    } else if (upperLine.contains('E_OUTPUT_START') ||
        upperLine.contains('E_OUTPUT START')) {
      // E_OUTPUT_START_X 명령어: RUNNING 상태 확인 (이미 명령어 전송 직후 true로 설정됨)
      // 명령어 전송 직후 _isRunning = true로 설정되므로, START 수신 시에는 상태 확인만
      if (!_tcpService.isRunning) {
        debugPrint(
          '[$timestamp] ⚠️  E_OUTPUT_START 수신 시 RUNNING 상태가 false임 (명령어 전송 직후 true로 설정되어야 함)',
        );
        _tcpService.setRunningState(true);
      }

      int? basketIndex;
      final eOutputStartMatch = RegExp(
        r'E_OUTPUT_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (eOutputStartMatch != null) {
        final index = int.tryParse(eOutputStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      // E_OUTPUT_START_5를 받으면 E_OUTPUT_5만 제거해야 함
      final parsedValue = eOutputStartMatch != null
          ? int.tryParse(eOutputStartMatch.group(1) ?? '')
          : null;

      if (parsedValue != null) {
        debugPrint('[$timestamp] ✅ E_OUTPUT_START 수신 확인: 파싱된 값=$parsedValue');
        debugPrint('  - 제거 대상 명령어: E_OUTPUT_$parsedValue');

        // E_OUTPUT 명령어만 제거 (OUTPUT은 제거하지 않음)
        _tcpService.removeEOutputCommand(parsedValue);
      }

      if (basketIndex != null) {
        final index = basketIndex;

        // OUTPUT 명령어 수행 시 해당 바스켓의 CLEAN, SHAPING, SHAKE 명령어도 제거
        _tcpService.removeCleanCommand(index);
        _tcpService.removeShakeCommand(index);
        _tcpService.removeShapingCommand(index);

        // 출력 중인 바스켓으로 표시 (오버쿡 체크에서 이머전시 명령어 추가 방지)
        _tcpService.setBasketOutputting(index);

        setState(() {
          // START 메시지는 상태 메시지 표시 안 함 (MOTION_START에서 표시)
          _basketStates[index] = _basketStates[index].copyWith(
            isOutputting: false, // START에서는 상태 메시지 표시 안 함
            isCooking: false, // 해당 바스켓의 조리 타이머만 멈춤
            clearPendingMoveTo: true, // 꺼내기 중이면 이동 예정 정보 제거
            isWaiting: false,
            isArrivingSoon: false,
          );
        });
        debugPrint('[$timestamp] 📤 E_OUTPUT_START 명령어 수신: ${index + 1}번 바스켓');
        // 꺼내기 시작 음성 재생 (파이썬 프로젝트와 동일)
        SoundService.instance.playOutputStart(index + 1);
        debugPrint(
          '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
        );
        debugPrint('  - ${index + 1}번 바스켓 조리 타이머 멈춤 (isCooking: false)');
      } else {
        debugPrint('[$timestamp] ⚠️  E_OUTPUT_START 명령어 수신 (바스켓 번호 파싱 실패)');
        debugPrint(
          '  - RUNNING 상태: ${_tcpService.isRunning} (명령어 전송 직후 true로 설정됨)',
        );
      }

      // 처리 중 상태도 해제 (E_OUTPUT_START를 받았으므로 명령어 처리가 시작됨)
      _tcpService.setProcessingState(false);
    } else if (upperLine.contains('TIMER_START') ||
        upperLine.contains('TIMER START')) {
      int? basketIndex;
      final timerStartMatch = RegExp(
        r'TIMER_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (timerStartMatch != null) {
        final index = int.tryParse(timerStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        final basket = _basketStates[index];
        if (basket.selectedMenu != null && basket.cookRemainingTime > 0) {
          setState(() {
            _basketStates[index] = basket.copyWith(
              isCooking: true,
              isStopped: false,
              isWaiting: false,
            );
          });
          debugPrint(
            '[$timestamp] TIMER_START received: basket ${index + 1} timer start',
          );
        } else {
          debugPrint(
            '[$timestamp] TIMER_START received but basket ${index + 1} has no menu/time',
          );
        }
      } else {
        debugPrint('[$timestamp] TIMER_START received but basket parse failed');
      }
    } else if (upperLine.contains('TIMER_STOP') ||
        upperLine.contains('TIMER STOP')) {
      // TIMER_STOP_X 명령어: 해당 슬롯의 타이머 정지 (파이썬 프로젝트와 동일)
      int? basketIndex;
      final timerStopMatch = RegExp(
        r'TIMER_STOP[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (timerStopMatch != null) {
        final index = int.tryParse(timerStopMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        setState(() {
          // 타이머 정지 (제거하지 않고 정지만)
          _basketStates[index] = _basketStates[index].copyWith(
            isCooking: false, // 조리 타이머 정지
            isPreFrying: false, // 초벌 타이머 정지
            isShaking: false, // 흔들기 타이머 정지
            isShaping: false, // 성형 타이머 정지
            // 오버쿡 상태는 유지
          );
        });
        debugPrint(
          '[$timestamp] ⏸️  TIMER_STOP 명령어 수신: ${index + 1}번 바스켓 타이머 정지',
        );
      } else {
        debugPrint('[$timestamp] ⚠️  TIMER_STOP 명령어 수신 (바스켓 번호 파싱 실패)');
      }
    } else if (upperLine.contains('OUTPUT_MOTION_START') ||
        upperLine.contains('OUTPUT MOTION START')) {
      // OUTPUT_MOTION_START_X 명령어: 해당 바스켓의 타이머 정지
      // E_OUTPUT_MOTION_START, OUTPUT_MOTION_START 모두 여기서 처리됨
      // SHAPING_MOTION_START는 제외 (별도 처리)

      // 각 MOTION_START 타입 확인
      final isEOutputMotionStart = upperLine.contains('E_OUTPUT_MOTION_START');

      int? basketIndex;
      int? parsedValue;
      final outputMotionStartMatch = RegExp(
        r'OUTPUT_MOTION_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (outputMotionStartMatch != null) {
        parsedValue = int.tryParse(outputMotionStartMatch.group(1) ?? '');
        if (parsedValue != null) {
          // OUTPUT_5면 인덱스 5 (6번 바스켓), OUTPUT_4면 인덱스 4 (5번 바스켓)
          if (parsedValue >= 0 && parsedValue < _basketStates.length) {
            basketIndex = parsedValue;
          }
        }
      }

      // MOTION_START는 명령어 제거하지 않음 (단순히 타이머만 정지)
      if (isEOutputMotionStart && parsedValue != null) {
        debugPrint(
          '[$timestamp] 🔍 E_OUTPUT_MOTION_START 감지: 파싱된 값=$parsedValue',
        );
        debugPrint('  - MOTION_START는 명령어 제거하지 않음 (타이머만 정지)');
      }

      if (basketIndex != null) {
        final index = basketIndex; // null 체크 후 로컬 변수로 사용

        setState(() {
          // 해당 바스켓의 타이머 정지 및 상태 메시지 표시
          // 오버쿡 상태는 유지 (isOvercooking: true로 유지하여 UI에 오버쿡 +mm:ss 표시)
          _basketStates[index] = _basketStates[index].copyWith(
            isCooking: false, // 조리 타이머 정지
            isPreFrying: false, // 초벌 타이머 정지
            isShaking: false, // 흔들기 타이머 정지
            isShaping: false, // 성형 표시 안 함
            isOutputting: true, // 꺼내기중 표시
            isOutputQueued: false, // 대기 해제
            isStopped: false,
          );
        });
        debugPrint(
          '[$timestamp] ⏸️  OUTPUT_MOTION_START 명령어 수신: ${index + 1}번 바스켓 타이머 정지',
        );
        debugPrint('  - ${index + 1}번 바스켓: 꺼내기중 상태 표시');
        debugPrint('  - ${index + 1}번 바스켓의 타이머 정지 (오버쿡 상태는 유지)');
      } else {
        debugPrint(
          '[$timestamp] ⚠️  OUTPUT_MOTION_START 명령어 수신 (바스켓 번호 파싱 실패)',
        );
      }
    } else if (upperLine.contains('SHAPING_MOTION_END') ||
        upperLine.contains('SHAPING MOTION END') ||
        upperLine.contains('SHAPING2_MOTION_END') ||
        upperLine.contains('SHAPING2 MOTION END')) {
      // SHAPING_MOTION_END_X / SHAPING2_MOTION_END_X: 성형 완료 표시 (물리적 성형 끝남)
      int? basketIndex;
      final shapingMotionEndMatch = RegExp(
        r'SHAPING2?_MOTION_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shapingMotionEndMatch != null) {
        final index = int.tryParse(shapingMotionEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        final basket = _basketStates[index];
        final shouldResumeCooking =
            basket.selectedMenu != null &&
            !basket.isOutputting &&
            (basket.cookRemainingTime > 0 ||
                (basket.cookRemainingTime == 0 && basket.isOvercooking));
        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaping: false,
            hasShapingCompleted: true,
            isStopped: false,
            isCooking: shouldResumeCooking, // MOTION_END에서 타이머 재개
          );
        });
        debugPrint(
          '[$timestamp] ✅ SHAPING_MOTION_END 명령어 수신: ${index + 1}번 바스켓 성형 완료 (타이머 재개: $shouldResumeCooking)',
        );
      } else {
        debugPrint('[$timestamp] ⚠️  SHAPING_MOTION_END 명령어 수신 (바스켓 번호 파싱 실패)');
      }
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();
    } else if (upperLine.contains('OUTPUT_MOTION_END') ||
        upperLine.contains('OUTPUT MOTION END')) {
      // OUTPUT_MOTION_END_X / E_OUTPUT_MOTION_END_X: 꺼내기 완료 표시 (물리적 꺼내기 끝남)
      int? basketIndex;
      final outputMotionEndMatch = RegExp(
        r'(?:E_SHAPING_)?(?:E_)?(?:SHAPING_)?OUTPUT_MOTION_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (outputMotionEndMatch != null) {
        final index = int.tryParse(outputMotionEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        final basket = _basketStates[index];
        final wasBasket1Empty = _basketStates[0].isEmpty;

        // 출력 중인 바스켓 상태 해제
        _tcpService.clearBasketOutputting(index);
        _tcpService.removeOutputCommand(index);

        // 최근 토출된 바스켓 정보 저장 (OUT_1_ON, OUT_2_ON 수신 시 사용)
        _lastOutputMenu = basket.selectedMenu;
        _lastOutputSauce = null;
        _lastOutputShakingCompleted = basket.hasShakingCompleted;
        _lastOutputShapingCompleted = basket.hasShapingCompleted;

        // 생산 기록 추가
        if (basket.selectedMenu != null) {
          ProductionDataService.instance.addProduction(
            menuName: basket.selectedMenu!.name,
            cookTime: basket.selectedMenu!.cookTime,
            overcookTime: basket.overcookTime,
            basketIndex: index,
          );
        }

        // 조리완료 음성 재생
        if (basket.selectedMenu != null) {
          SoundService.instance.playOutputComplete();
        }

        // 바스켓을 비어있음으로 초기화
        debugPrint(
          '  [DEBUG] OUTPUT_MOTION_END setState 직전: ${index + 1}번 바스켓 selectedMenu=${_basketStates[index].selectedMenu?.name ?? "null"}, isEmpty=${_basketStates[index].isEmpty}',
        );
        setState(() {
          _basketStates[index] = BasketState(
            basketNumber: index + 1,
            isOutputting: false,
            isInitializing: false,
            hasShapingCompleted: false,
          );
          _shapingSuppressedBaskets.remove(index);
          _aiEarlyShakeBaskets.remove(index);
          debugPrint(
            '  [DEBUG] OUTPUT_MOTION_END setState 내부: ${index + 1}번 바스켓 selectedMenu=${_basketStates[index].selectedMenu?.name ?? "null"}, isEmpty=${_basketStates[index].isEmpty}',
          );
        });

        debugPrint(
          '[$timestamp] ✅ OUTPUT_MOTION_END 명령어 수신: ${index + 1}번 바스켓 비어있음으로 초기화',
        );
        debugPrint('  - 최근 토출 정보 저장: 메뉴=${_lastOutputMenu?.name ?? "없음"}');

        // 1번 바스켓이 비어지는 순간: 초벌 완료 팝업 체크
        if (index == 0 &&
            !wasBasket1Empty &&
            !_isEmergencyStopped &&
            _preFryPopupDelay == 0 &&
            !_manualFryerState.isEmpty &&
            !_manualFryerState.isPreFrying &&
            _manualFryerState.selectedMenu != null &&
            _basketStates[0].isEmpty &&
            !_basketStates[0].isUnavailable &&
            !_hasShownMoveDialog) {
          _shouldShowMoveDialog = true;
          if (_preFryDelayDone) _isDelayedPopup = true;
        }

        // MOVE 재체크 + 상태 검증
        WidgetsBinding.instance.addPostFrameCallback((_) {
          debugPrint(
            '  [DEBUG] OUTPUT_MOTION_END 프레임 빌드 후: ${index + 1}번 바스켓 selectedMenu=${_basketStates[index].selectedMenu?.name ?? "null"}, isEmpty=${_basketStates[index].isEmpty}',
          );
          _checkAndAddMoveCommand();
        });
      } else {
        debugPrint('[$timestamp] ✅ OUTPUT_MOTION_END 명령어 수신 (바스켓 번호 파싱 실패)');
      }
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();
    } else if (upperLine.contains('OUTPUT_END') ||
        upperLine.contains('OUTPUT END')) {
      // OUTPUT_END_X 명령어: RUNNING 해제 + 바스켓 초기화 + 생산기록 + 큐 재개
      // E_OUTPUT_END도 포함
      final queueLengthBefore = _tcpService.queueLength;
      _tcpService.setRunningState(false);

      int? basketIndex;
      // 모든 OUTPUT_END 유형에서 바스켓 인덱스 추출
      // E_OUTPUT_END_5, OUTPUT_END_5 모두 매칭
      final outputEndMatch = RegExp(
        r'(?:E_)?OUTPUT_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (outputEndMatch != null) {
        final index = int.tryParse(outputEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;

        // MOTION_END에서 이미 바스켓 초기화 완료, 여기서는 잔여 정리만
        _tcpService.clearBasketOutputting(index);
        _tcpService.removeOutputCommand(index);

        debugPrint(
          '[$timestamp] ✅ OUTPUT_END 명령어 수신: ${index + 1}번 바스켓 (MOTION_END에서 이미 초기화됨)',
        );
        debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
        debugPrint('  - 큐에 대기 중인 명령어: $queueLengthBefore개');

        _tcpService.processQueue();

        WidgetsBinding.instance.addPostFrameCallback((_) {
          _checkAndAddMoveCommand();
        });
      } else {
        debugPrint('[$timestamp] ⚠️  OUTPUT_END 명령어 수신 (바스켓 번호 파싱 실패)');
        debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
        // 바스켓 번호가 없으면 모든 출력 중인 바스켓 초기화
        for (int i = 0; i < _basketStates.length; i++) {
          if (_basketStates[i].isOutputting &&
              _basketStates[i].selectedMenu != null) {
            ProductionDataService.instance.addProduction(
              menuName: _basketStates[i].selectedMenu!.name,
              cookTime: _basketStates[i].selectedMenu!.cookTime,
              overcookTime: _basketStates[i].overcookTime,
              basketIndex: i,
            );
          }
        }
        setState(() {
          for (int i = 0; i < _basketStates.length; i++) {
            if (_basketStates[i].isOutputting) {
              _tcpService.clearBasketOutputting(i);
              _basketStates[i] = BasketState(
                basketNumber: i + 1,
                isOutputting: false,
                isInitializing: false,
              );
              _shapingSuppressedBaskets.remove(i);
              _aiEarlyShakeBaskets.remove(i);
            }
          }
        });
        _tcpService.clearAllBasketOutputting();
        _tcpService.processQueue();
        // 바스켓이 비워졌으므로 이동 체크
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _checkAndAddMoveCommand();
        });
      }
    } else if (upperLine.contains('SHAPING_START') ||
        upperLine.contains('SHAPING START') ||
        upperLine.contains('SHAPING2_START') ||
        upperLine.contains('SHAPING2 START')) {
      // SHAPING_START_X / SHAPING2_START_X 명령어: 성형 시작 (타이머는 계속 진행, 상태 메시지만 표시)
      int? basketIndex;
      final shapingStartMatch = RegExp(
        r'SHAPING2?_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shapingStartMatch != null) {
        final index = int.tryParse(shapingStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;

        // SHAPING_START_5 또는 SHAPING2_START_5를 받으면 해당 SHAPING 명령어 제거
        _tcpService.removeShapingCommand(index);

        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaping: true, // 성형 중 상태 표시
          );
        });
        debugPrint(
          '[$timestamp] 🔧 SHAPING_START 명령어 수신: ${index + 1}번 바스켓 성형 시작',
        );
        debugPrint('  - SHAPING/SHAPING2_$index 명령어 제거 완료');
      } else {
        debugPrint('[$timestamp] ⚠️  SHAPING_START 명령어 수신 (바스켓 번호 파싱 실패)');
      }
    } else if ((upperLine.contains('SHAPING_MOTION_START') ||
        upperLine.contains('SHAPING MOTION START') ||
        upperLine.contains('SHAPING2_MOTION_START') ||
        upperLine.contains('SHAPING2 MOTION START'))) {
      // SHAPING_MOTION_START_X / SHAPING2_MOTION_START_X: 성형 동작 시작
      int? basketIndex;
      final shapingMotionStartMatch = RegExp(
        r'SHAPING2?_MOTION_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shapingMotionStartMatch != null) {
        final index = int.tryParse(shapingMotionStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isCooking: false, // 조리 타이머 정지
            isPreFrying: false, // 초벌 타이머 정지
            isShaking: false, // 흔들기 타이머 정지
            isShaping: true, // 성형 중 표시
            isOutputting: false, // 꺼내기는 아님
            isStopped: false,
          );
        });
        // 성형 억제 목록에서 제거 (성형이 실제로 시작됨)
        if (_shapingSuppressedBaskets.remove(index)) {
          debugPrint('  - ${index + 1}번 바스켓: 성형 억제 목록에서 제거 (성형 시작됨)');
        }
        debugPrint(
          '[$timestamp] ⏸️  SHAPING_MOTION_START 명령어 수신: ${index + 1}번 바스켓 타이머 정지',
        );
        debugPrint('  - ${index + 1}번 바스켓: 성형 중 상태 표시');
      } else {
        debugPrint(
          '[$timestamp] ⚠️  SHAPING_MOTION_START 명령어 수신 (바스켓 번호 파싱 실패)',
        );
      }
    } else if ((upperLine.contains('SHAPING_END') ||
        upperLine.contains('SHAPING END') ||
        upperLine.contains('SHAPING2_END') ||
        upperLine.contains('SHAPING2 END'))) {
      // SHAPING_END_X / SHAPING2_END_X: 성형 완료 → RUNNING 해제 + 큐 재개
      int? basketIndex;
      final shapingEndMatch = RegExp(
        r'SHAPING2?_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shapingEndMatch != null) {
        final index = int.tryParse(shapingEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      // pending 정리: START가 누락되는 환경 대비
      if (basketIndex != null) {
        _tcpService.removeShapingCommand(basketIndex);
      } else {
        _tcpService.clearPendingByPrefix('SHAPING_');
        _tcpService.clearPendingByPrefix('SHAPING2_');
      }

      final queueLengthBefore = _tcpService.queueLength;
      _tcpService.setRunningState(false);

      if (basketIndex != null) {
        final index = basketIndex;
        final basket = _basketStates[index];

        // 타이머 재개 조건: 메뉴가 있고, 꺼내기 중이 아닐 때
        final shouldResumeCooking =
            basket.selectedMenu != null &&
            !basket.isOutputting &&
            (basket.cookRemainingTime > 0 ||
                (basket.cookRemainingTime == 0 && basket.isOvercooking));

        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaping: false,
            hasShapingCompleted: true, // 성형 완료 플래그
            isCooking: shouldResumeCooking, // 타이머 재개
          );
        });
        debugPrint(
          '[$timestamp] ✅ SHAPING_END 명령어 수신: ${index + 1}번 바스켓 성형 완료',
        );
        if (shouldResumeCooking) {
          debugPrint('  - ${index + 1}번 바스켓: 타이머 재개');
        }
      } else {
        debugPrint('[$timestamp] ⚠️  SHAPING_END 명령어 수신 (바스켓 번호 파싱 실패)');
      }

      debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
      debugPrint('  - 명령어 전송 재개 가능');
      debugPrint('  - 큐에 대기 중인 명령어: $queueLengthBefore개');
      debugPrint('  - 큐 처리 재개 중...');
      _tcpService.processQueue();
      debugPrint('  - 큐 처리 재개 완료');
    } else if ((upperLine.contains('SHAKE_START') ||
        upperLine.contains('SHAKE START'))) {
      // SHAKE_START_X 명령어: 흔들기 시작 (타이머는 계속 진행, 상태 메시지만 표시)
      // SHAKE_START_5를 받으면 SHAKE_5 명령어 제거
      int? basketIndex;
      final shakeStartMatch = RegExp(
        r'SHAKE_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shakeStartMatch != null) {
        final index = int.tryParse(shakeStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;

        // SHAKE_START_5를 받으면 SHAKE_5 명령어 제거
        _tcpService.removeShakeCommand(index);

        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaking: true, // 흔들기 중 상태 표시
          );
        });
        debugPrint(
          '[$timestamp] 🔧 SHAKE_START 명령어 수신: ${index + 1}번 바스켓 흔들기 시작',
        );
        debugPrint('  - SHAKE_$index 명령어 제거 완료');
      } else {
        debugPrint('[$timestamp] ⚠️  SHAKE_START 명령어 수신 (바스켓 번호 파싱 실패)');
      }
    } else if ((upperLine.contains('SHAKE_MOTION_START') ||
        upperLine.contains('SHAKE MOTION START'))) {
      // SHAKE_MOTION_START_X 명령어: 흔들기 동작 시작 (흔들기만 표시)
      int? basketIndex;
      final shakeMotionStartMatch = RegExp(
        r'SHAKE_MOTION_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shakeMotionStartMatch != null) {
        final index = int.tryParse(shakeMotionStartMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        final index = basketIndex;
        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaking: true, // 흔들기 중 표시
            isShaping: false, // 성형은 아님
            isOutputting: false, // 꺼내기는 아님
            isStopped: false,
            // 타이머는 계속 진행 (isCooking, isPreFrying 유지)
          );
        });
        debugPrint(
          '[$timestamp] 🔄 SHAKE_MOTION_START 명령어 수신: ${index + 1}번 바스켓 흔들기 시작 (타이머 계속 진행)',
        );
        debugPrint('  - ${index + 1}번 바스켓: 흔들기 중 상태 표시');
      } else {
        debugPrint('[$timestamp] ⚠️  SHAKE_MOTION_START 명령어 수신 (바스켓 번호 파싱 실패)');
      }
    } else if ((upperLine.contains('SHAKE_END') ||
        upperLine.contains('SHAKE END'))) {
      // SHAKE_END_X 명령어: 흔들기 완료 → RUNNING 해제 + 큐 재개

      int? basketIndex;
      final shakeEndMatch = RegExp(
        r'SHAKE_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shakeEndMatch != null) {
        final index = int.tryParse(shakeEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      // pending 정리: START가 누락되는 환경 대비
      if (basketIndex != null) {
        _tcpService.removeShakeCommand(basketIndex);
      } else {
        _tcpService.clearPendingByPrefix('SHAKE_');
      }

      final queueLengthBefore = _tcpService.queueLength;
      _tcpService.setRunningState(false);

      if (basketIndex != null) {
        final index = basketIndex;

        setState(() {
          _basketStates[index] = _basketStates[index].copyWith(
            isShaking: false, // 흔들기 완료
            hasShakingCompleted: true, // 흔들기 완료 플래그
            // 타이머는 흔들기 중에도 계속 진행했으므로 별도 재개 불필요
          );
        });
        debugPrint('[$timestamp] ✅ SHAKE_END 명령어 수신: ${index + 1}번 바스켓 흔들기 완료');
      } else {
        debugPrint('[$timestamp] ⚠️  SHAKE_END 명령어 수신 (바스켓 번호 파싱 실패)');
      }

      debugPrint('  - RUNNING 상태 변경: ${_tcpService.isRunning} → false');
      debugPrint('  - 명령어 전송 재개 가능');
      debugPrint('  - 큐에 대기 중인 명령어: $queueLengthBefore개');
      debugPrint('  - 큐 처리 재개 중...');
      _tcpService.processQueue();
      debugPrint('  - 큐 처리 재개 완료');
    } else if ((upperLine.contains('SHAKE_MOTION_END') ||
        upperLine.contains('SHAKE MOTION END'))) {
      // SHAKE_MOTION_END_X 명령어: 흔들기 완료 표시 (물리적 흔들기 끝남)
      int? basketIndex;
      final shakeMotionEndMatch = RegExp(
        r'SHAKE_MOTION_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      if (shakeMotionEndMatch != null) {
        final index = int.tryParse(shakeMotionEndMatch.group(1) ?? '');
        if (index != null && index >= 0 && index < _basketStates.length) {
          basketIndex = index;
        }
      }

      if (basketIndex != null) {
        setState(() {
          _basketStates[basketIndex!] = _basketStates[basketIndex].copyWith(
            isShaking: false,
            hasShakingCompleted: true,
            isStopped: false,
          );
        });
        debugPrint(
          '[$timestamp] ✅ SHAKE_MOTION_END 명령어 수신: ${basketIndex + 1}번 바스켓 흔들기 완료',
        );
      } else {
        debugPrint('[$timestamp] ⚠️  SHAKE_MOTION_END 명령어 수신 (바스켓 번호 파싱 실패)');
      }
      // 마지막 명령어의 motion_end 수신 여부 업데이트
      _tcpService.setLastCommandMotionEndReceived();
    } else if (upperLine.contains('CLEAN_UP_START') ||
        upperLine.contains('CLEAN UP START')) {
      // CLEAN_UP_START_X: 튀김기 청소 시작 (로봇 응답)
      final cleanStartMatch = RegExp(
        r'CLEAN_UP_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final basketIndex = cleanStartMatch != null
          ? int.tryParse(cleanStartMatch.group(1) ?? '')
          : null;

      if (basketIndex != null && basketIndex >= 0 && basketIndex < 6) {
        // pending에서 CLEAN_UP 명령어 제거 (재전송 중지)
        _tcpService.removeCleanUpCommand(basketIndex);
        _tcpService.setRunningState(true); // RUNNING 상태 설정 (재전송 방지)

        setState(() {
          _basketStates[basketIndex] = _basketStates[basketIndex].copyWith(
            isCleaning: true,
            isCleaningDone: false,
          );
        });
        debugPrint(
          '[$timestamp] 🧹 CLEAN_UP_START 수신: ${basketIndex + 1}번 바스켓 청소 시작',
        );
        LogService.instance.info(
          'CLEAN_UP_START 수신: ${basketIndex + 1}번 바스켓 청소 시작',
        );
      }
    } else if (upperLine.contains('CLEAN_UP_END') ||
        upperLine.contains('CLEAN UP END')) {
      // CLEAN_UP_END_X: 튀김기 청소 완료 (로봇 응답) → 버튼 "청소 끝"으로 변경
      final cleanEndMatch = RegExp(
        r'CLEAN_UP_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final basketIndex = cleanEndMatch != null
          ? int.tryParse(cleanEndMatch.group(1) ?? '')
          : null;

      if (basketIndex != null && basketIndex >= 0 && basketIndex < 6) {
        setState(() {
          _basketStates[basketIndex] = _basketStates[basketIndex].copyWith(
            isCleaning: false,
            isCleaningDone: true,
          );
        });
        debugPrint(
          '[$timestamp] ✅ CLEAN_UP_END 수신: ${basketIndex + 1}번 바스켓 청소 완료 → "청소 끝" 버튼 활성화',
        );
        LogService.instance.info(
          'CLEAN_UP_END 수신: ${basketIndex + 1}번 바스켓 청소 완료',
        );
      }

      // RUNNING 해제 + 큐 재개
      _tcpService.setRunningState(false);
      _tcpService.processQueue();
    } else if (upperLine.contains('CLEAN_DOWN_START') ||
        upperLine.contains('CLEAN DOWN START')) {
      // CLEAN_DOWN_START_X: 청소 끝 동작 시작 (로봇 응답)
      final cleanDownStartMatch = RegExp(
        r'CLEAN_DOWN_START[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final basketIndex = cleanDownStartMatch != null
          ? int.tryParse(cleanDownStartMatch.group(1) ?? '')
          : null;

      if (basketIndex != null && basketIndex >= 0 && basketIndex < 6) {
        _tcpService.removeCleanDownCommand(basketIndex);
        _tcpService.setRunningState(true); // RUNNING 상태 설정 (재전송 방지)
        debugPrint(
          '[$timestamp] 🧹 CLEAN_DOWN_START 수신: ${basketIndex + 1}번 바스켓',
        );
        LogService.instance.info(
          'CLEAN_DOWN_START 수신: ${basketIndex + 1}번 바스켓',
        );
      }
    } else if (upperLine.contains('CLEAN_DOWN_END') ||
        upperLine.contains('CLEAN DOWN END')) {
      // CLEAN_DOWN_END_X: 청소 끝 동작 완료 (로봇 응답) → 상태 초기화
      final cleanDownEndMatch = RegExp(
        r'CLEAN_DOWN_END[_\s]?(\d+)',
        caseSensitive: false,
      ).firstMatch(upperLine);
      final basketIndex = cleanDownEndMatch != null
          ? int.tryParse(cleanDownEndMatch.group(1) ?? '')
          : null;

      if (basketIndex != null && basketIndex >= 0 && basketIndex < 6) {
        setState(() {
          _basketStates[basketIndex] = _basketStates[basketIndex].copyWith(
            isCleaning: false,
            isCleaningDone: false,
          );
        });
        debugPrint(
          '[$timestamp] ✅ CLEAN_DOWN_END 수신: ${basketIndex + 1}번 바스켓 청소 프로세스 완료',
        );
        LogService.instance.info(
          'CLEAN_DOWN_END 수신: ${basketIndex + 1}번 바스켓 청소 완료',
        );
      }

      // RUNNING 해제 + 큐 재개
      _tcpService.setRunningState(false);
      _tcpService.processQueue();
    } else if (upperLine.contains('INIT_OUT')) {
      // INIT_OUT_1_ON_OKAY 등 INIT 응답 메시지 → 무시 (에코 아님, 확인 응답)
      debugPrint('[$timestamp] ✅ INIT 응답 수신: $upperLine (무시)');
    } else if (upperLine.contains('OUT_1_ON')) {
      // OUT_1_ON: 로봇 1번 신호 → 2번 완료트레이에 메뉴 채우기
      // INIT 에코인 경우 _lastOutputMenu가 null이라 무해함
      _lastOutputTrayIndex = 1;
      debugPrint(
        '[$timestamp] 📥 OUT_1_ON 수신: 2번 완료트레이 (${_lastOutputMenu?.name ?? "메뉴없음 → 무시"})',
      );
      if (_lastOutputMenu != null) {
        setState(() {
          _completeTrayStates[1] = CompleteTrayState(
            trayNumber: 2,
            menu: _lastOutputMenu,
            sauce: _lastOutputSauce,
            completedTime: DateTime.now(),
            hasShakingCompleted: _lastOutputShakingCompleted,
            hasShapingCompleted: _lastOutputShapingCompleted,
          );
        });
        LogService.instance.info(
          '2번 완료트레이 완료: ${_lastOutputMenu?.name ?? "메뉴 없음"}',
        );
      }
    } else if (upperLine.contains('OUT_2_ON')) {
      // OUT_2_ON: 로봇 2번 신호 → 1번 완료트레이에 메뉴 채우기
      // INIT 에코인 경우 _lastOutputMenu가 null이라 무해함
      _lastOutputTrayIndex = 0;
      debugPrint(
        '[$timestamp] 📥 OUT_2_ON 수신: 1번 완료트레이 (${_lastOutputMenu?.name ?? "메뉴없음 → 무시"})',
      );
      if (_lastOutputMenu != null) {
        setState(() {
          _completeTrayStates[0] = CompleteTrayState(
            trayNumber: 1,
            menu: _lastOutputMenu,
            sauce: _lastOutputSauce,
            completedTime: DateTime.now(),
            hasShakingCompleted: _lastOutputShakingCompleted,
            hasShapingCompleted: _lastOutputShapingCompleted,
          );
        });
        LogService.instance.info(
          '1번 완료트레이 완료: ${_lastOutputMenu?.name ?? "메뉴 없음"}',
        );
      }
    } else if (upperLine.contains('OUT_1_OFF')) {
      // OUT_1_OFF: 2번 완료트레이에서 꺼냄
      debugPrint('[$timestamp] 📤 OUT_1_OFF 수신: 2번 완료트레이 비움');
      setState(() {
        _completeTrayStates[1] = CompleteTrayState(
          trayNumber: 2,
          menu: null,
          sauce: null,
          isOutputting: false,
        );
      });
    } else if (upperLine.contains('OUT_2_OFF')) {
      // OUT_2_OFF: 1번 완료트레이에서 꺼냄
      debugPrint('[$timestamp] 📤 OUT_2_OFF 수신: 1번 완료트레이 비움');
      setState(() {
        _completeTrayStates[0] = CompleteTrayState(
          trayNumber: 1,
          menu: null,
          sauce: null,
          isOutputting: false,
        );
      });
    } else {
      // 기타 명령어 수신
      debugPrint('[$timestamp] 📋 기타 명령어 수신: "$trimmedLine"');
    }
  }

  @override
  void dispose() {
    if (HomePage.instance == this) {
      HomePage.instance = null;
    }
    _timer?.cancel();
    _macroTimer?.cancel();
    _serverSubscription?.cancel();
    _queueUpdateSubscription?.cancel();
    _robotCommandSubscription?.cancel();
    _robotFeedbackSubscription?.cancel();
    _commandSentSubscription?.cancel();
    _resetBasket1UnavailableSubscription?.cancel();
    _emergencyStopSubscription?.cancel();
    _collisionClearedSubscription?.cancel();
    _gripErrorSubscription?.cancel();
    _outOffSubscription?.cancel();
    _macroService.unregisterToggleCallback();
    _tcpService.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() {
        // AI 모드: 바스켓 사용 수에 따른 생산량 기능 자동 전환
        // (AI 모드 선택 시에만 동작, 레시피/생산량 모드에서는 수동 설정 유지)
        // 1번 바스켓(index 0)이 차있으면 바스켓 개수 상관없이 생산량 모드
        if (ConfigService.isAiMode()) {
          final occupiedCount = _basketStates
              .where((b) => b.selectedMenu != null)
              .length;
          final basket1Occupied =
              ConfigService.isBasket1AlwaysAiMode() &&
              _basketStates[0].selectedMenu != null;
          final shouldBeProduction =
              basket1Occupied ||
              occupiedCount >= ConfigService.getAiModeBasketThreshold();
          if (shouldBeProduction != _aiAutoProduction) {
            _aiAutoProduction = shouldBeProduction;
            ConfigService.setAiAutoProduction(shouldBeProduction);
            debugPrint(
              '🔄 AI 자동 전환: ${shouldBeProduction ? "생산량 기능 ON" : "레시피 준수 기능 ON"} (사용 바스켓: $occupiedCount개, 1번바스켓: ${basket1Occupied ? "사용중" : "비어있음"})',
            );
          }
        }

        // E_OUTPUT_0가 큐에 있으면 1번 바스켓의 이동 예정 상태 제거
        final queueCommands = _tcpService.queueCommands;
        if (queueCommands.contains('E_OUTPUT_0') &&
            _basketStates[0].pendingMoveTo != null) {
          final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
          _basketStates[0] = _basketStates[0].copyWith(
            clearPendingMoveTo: true,
            isWaiting: false,
            isArrivingSoon: false,
          );
          // 목적지 바스켓의 예약 상태 해제
          if (currentPendingMoveTo != null &&
              currentPendingMoveTo >= 2 &&
              currentPendingMoveTo <= 6) {
            final targetBasketIndex = currentPendingMoveTo - 1;
            _basketStates[targetBasketIndex] = _basketStates[targetBasketIndex]
                .copyWith(isWaiting: false, isArrivingSoon: false);
          }
          // 모든 바스켓의 예약 상태 초기화
          for (int j = 1; j < _basketStates.length; j++) {
            _basketStates[j] = _basketStates[j].copyWith(
              isWaiting: false,
              isArrivingSoon: false,
            );
          }
          debugPrint(
            '  - 타이머 틱: E_OUTPUT_0 큐 확인, 1번 바스켓 "$currentPendingMoveTo번으로 이동 예정" 상태 메시지 제거',
          );
        }

        // 1번 바스켓 점유 상태를 TcpService에 업데이트 (성형 실행 보류 판단용)
        _tcpService.setBasket1Occupied(!_basketStates[0].isEmpty);

        // 성형 억제 (최후의 수단, AI 모드에서만)
        // AI 스케줄러로 최대한 미리 성형하고, 그래도 안 된 경우에만 억제
        // 억제 조건: 해당 바스켓 자체가 OUTPUT 대기(오버쿡) → 성형할 의미 없음
        if (ConfigService.isProductionMode()) {
          // 같은 바스켓이 오버쿡 상태이거나 OUTPUT 대기 중이면 해당 SHAPING만 제거
          final queueCommands = _tcpService.queueCommands;
          for (int i = 0; i < _basketStates.length; i++) {
            final basket = _basketStates[i];
            if (basket.selectedMenu == null) continue;

            final shapingCmd = 'SHAPING_$i';
            final shaping2Cmd = 'SHAPING2_$i';
            final hasShapingInQueue =
                queueCommands.contains(shapingCmd) ||
                queueCommands.contains(shaping2Cmd);

            if (hasShapingInQueue) {
              // 최후의 수단 억제: 해당 바스켓이 오버쿡이거나 이미 배출 중
              final shouldRemove =
                  basket.isOvercooking ||
                  basket.isOutputting ||
                  (basket.cookRemainingTime <= 0 && !basket.isCooking);

              if (shouldRemove) {
                _tcpService.removeShapingCommand(i);
                debugPrint(
                  '  🚫 [성형 억제-최후] ${i + 1}번 바스켓: SHAPING 제거 (오버쿡/배출중/조리완료)',
                );
              }
            }
          }

          // 억제 해제: 억제되었던 바스켓들 재시도
          if (_shapingSuppressedBaskets.isNotEmpty) {
            final basketsToProcess = List<int>.from(_shapingSuppressedBaskets);
            for (final basketIndex in basketsToProcess) {
              if (basketIndex >= 0 && basketIndex < _basketStates.length) {
                final basket = _basketStates[basketIndex];
                if (basket.selectedMenu != null &&
                    basket.isCooking &&
                    basket.cookRemainingTime > 0 &&
                    !basket.isShaping &&
                    !basket.hasShapingCompleted &&
                    !basket.isOutputting &&
                    !basket.isOvercooking &&
                    basket.selectedMenu!.shapeStartRemainingTime > 0) {
                  final shapingCommand = _getShapingCommand(basketIndex);
                  if (!queueCommands.contains(shapingCommand)) {
                    _tcpService.sendMessage(shapingCommand);
                    debugPrint(
                      '  - 성형 억제 해제: ${basketIndex + 1}번 바스켓 → $shapingCommand 추가',
                    );
                  }
                } else {
                  _shapingSuppressedBaskets.remove(basketIndex);
                }
              } else {
                _shapingSuppressedBaskets.remove(basketIndex);
              }
            }
          }
        }

        // 바스켓 타이머 업데이트 (초벌과 조리 동시 진행)
        for (int i = 0; i < _basketStates.length; i++) {
          final basket = _basketStates[i];
          if (basket.selectedMenu != null) {
            bool updated = false;
            int newPreFryTime = basket.preFryRemainingTime;
            int newCookTime = basket.cookRemainingTime;
            bool newIsPreFrying = basket.isPreFrying;
            bool newIsCooking = basket.isCooking;

            // 초벌 시간 감소
            if (basket.isPreFrying && basket.preFryRemainingTime > 0) {
              newPreFryTime = basket.preFryRemainingTime - 1;
              if (newPreFryTime == 0) {
                newIsPreFrying = false;
              }
              updated = true;
            }

            // 조리 시간 감소 (초벌과 동시에 진행)
            bool cookTimeJustFinished = false;
            bool shouldStartOvercooking = false;
            if (basket.isCooking && basket.cookRemainingTime > 0) {
              newCookTime = basket.cookRemainingTime - 1;
              if (newCookTime == 0) {
                newIsCooking = false;
                cookTimeJustFinished = true; // 조리 시간이 방금 끝남
                shouldStartOvercooking = true; // 오버쿡 모드 시작
              }
              updated = true;
            }
            // 초벌에서 이미 cookRemainingTime==0인 상태로 넘어온 경우
            // isCooking=false, isOvercooking=false, cookRemainingTime=0 → 오버쿡 시작 필요
            if (!basket.isCooking &&
                !basket.isOvercooking &&
                basket.cookRemainingTime == 0 &&
                basket.selectedMenu != null &&
                !basket.isOutputting &&
                !basket.isEmpty) {
              shouldStartOvercooking = true;
              updated = true;
            }

            // 성형 시작 트리거: "조리 남은 시간"이 설정값과 같아지는 순간 SHAPING 명령어 추가
            // 성형 억제는 최후의 수단 → 트리거 시점에서는 항상 큐에 추가
            // AI 스케줄러가 미리 실행했으면 이미 완료되어 hasShapingCompleted=true
            // 우선순위 시스템이 OUTPUT > SHAPING 순서를 보장
            if (basket.selectedMenu != null &&
                basket.isCooking &&
                newCookTime > 0 &&
                basket.selectedMenu!.shapeStartRemainingTime > 0 &&
                newCookTime == basket.selectedMenu!.shapeStartRemainingTime &&
                !basket.isShaping &&
                !basket.hasShapingCompleted) {
              final shapingCommand = _getShapingCommand(i);
              final queueCommands = _tcpService.queueCommands;
              if (!queueCommands.contains(shapingCommand)) {
                _tcpService.sendMessage(shapingCommand);
                debugPrint(
                  '  - 성형 트리거 도달: ${i + 1}번 바스켓 남은 ${newCookTime}초 → $shapingCommand 추가 (shapeStartRemainingTime: ${basket.selectedMenu!.shapeStartRemainingTime}초)',
                );
              } else {
                debugPrint(
                  '  - 성형 트리거 도달: ${i + 1}번 바스켓 남은 ${newCookTime}초 → $shapingCommand 이미 큐에 있음 (AI 스케줄러 또는 이전 추가)',
                );
              }
            }

            // 흔들기 트리거: "조리 경과 시간"이 총 조리시간의 shakeTimePercent%가 되는 순간 SHAKE 명령어 추가
            // AI 모드와 조리준수 모드 둘 다 적용
            if (basket.selectedMenu != null &&
                basket.isCooking &&
                newCookTime > 0 &&
                !basket.isShaking &&
                !basket.isOvercooking) {
              // 오버쿡 상태면 흔들기 추가하지 않음
              // 흔들기 시간 계산 (총 조리시간의 shakeTimePercent%)
              final totalCookTime = basket.selectedMenu!.cookTime;
              final shakeTimePercent =
                  ConfigService.getGlobalShakeTimePercent();
              final shakeTime =
                  ((totalCookTime * shakeTimePercent / 100).round()).clamp(
                    1,
                    totalCookTime,
                  );

              // 조리 경과 시간 계산 (총 조리시간 - 조리 남은 시간)
              final elapsedTime = totalCookTime - newCookTime;

              // 조리 경과 시간이 흔들기 시간과 같아지는 순간 SHAKE 명령어 추가
              // (elapsedTime이 shakeTime과 같을 때 = 경과 시간이 shakeTime%에 도달하는 시점)
              if (elapsedTime == shakeTime) {
                // AI 스케줄러가 이미 선행 실행한 경우 스킵
                if (_aiEarlyShakeBaskets.contains(i)) {
                  debugPrint(
                    '  - 흔들기 트리거 도달: ${i + 1}번 바스켓 경과 ${elapsedTime}초 → AI 스케줄러가 이미 선행 실행함 (스킵)',
                  );
                  _aiEarlyShakeBaskets.remove(i);
                } else {
                  final shakeCommand = 'SHAKE_$i';
                  final queueCommands = _tcpService.queueCommands;

                  // 오버쿡 긴급 상황 체크: E_OUTPUT이 큐/pending에 있거나,
                  // 다른 바스켓이 오버쿡 한계에 도달한 경우 SHAKE 추가하지 않음
                  // (E_OUTPUT이 우선이므로 SHAKE는 나중에 다시 트리거될 기회 없음, 하지만 오버쿡이 더 중요)
                  final hasEmergencyOutput = queueCommands.any(
                    (cmd) => cmd.toUpperCase().startsWith('E_OUTPUT_'),
                  );
                  final pendingCommands = _tcpService.getPendingCommands();
                  final hasPendingEmergency = pendingCommands.any(
                    (cmd) => cmd.toUpperCase().startsWith('E_OUTPUT_'),
                  );

                  // 다른 바스켓이 오버쿡 한계에 도달했는지 확인 (AI 모드에서만)
                  bool hasOvercookLimitReached = false;
                  if (ConfigService.isProductionMode()) {
                    for (int j = 0; j < _basketStates.length; j++) {
                      if (j == i) continue; // 현재 바스켓 제외
                      final otherBasket = _basketStates[j];
                      if (otherBasket.isOvercooking &&
                          otherBasket.selectedMenu != null) {
                        final otherTotalCookTime =
                            otherBasket.selectedMenu!.cookTime;
                        final overcookPercent =
                            ConfigService.getGlobalOvercookTimePercent();
                        final overcookLimit =
                            ((otherTotalCookTime * overcookPercent / 100)
                                    .round())
                                .clamp(1, otherTotalCookTime);
                        if (otherBasket.overcookTime >= overcookLimit &&
                            !otherBasket.isOutputting) {
                          hasOvercookLimitReached = true;
                          break;
                        }
                      }
                    }
                  }

                  if (hasEmergencyOutput ||
                      hasPendingEmergency ||
                      hasOvercookLimitReached) {
                    debugPrint(
                      '  - 흔들기 트리거 도달: ${i + 1}번 바스켓 경과 ${elapsedTime}초 (남은 ${newCookTime}초) → $shakeCommand 추가 차단 (오버쿡 긴급 상황)',
                    );
                    if (hasEmergencyOutput) debugPrint('    → E_OUTPUT 큐에 있음');
                    if (hasPendingEmergency)
                      debugPrint('    → E_OUTPUT pending에 있음');
                    if (hasOvercookLimitReached)
                      debugPrint('    → 다른 바스켓 오버쿡 한계 도달');
                  } else if (!queueCommands.contains(shakeCommand)) {
                    _tcpService.sendMessage(shakeCommand);
                    debugPrint(
                      '  - 흔들기 트리거 도달: ${i + 1}번 바스켓 경과 ${elapsedTime}초 (남은 ${newCookTime}초) → $shakeCommand 추가 (shakeTimePercent: $shakeTimePercent%, shakeTime: $shakeTime초, 총 조리시간: $totalCookTime초)',
                    );
                  } else {
                    debugPrint(
                      '  - 흔들기 트리거 도달: ${i + 1}번 바스켓 경과 ${elapsedTime}초 (남은 ${newCookTime}초) → $shakeCommand 이미 큐에 있음',
                    );
                  }
                } // AI 스케줄러 else 끝
              }
            }

            // 오버쿡 시간 증가 (꺼내기중/성형중/흔들기중이 아닐 때만)
            int newOvercookTime = basket.overcookTime;
            bool newIsOvercooking = basket.isOvercooking;
            if (basket.isOvercooking || shouldStartOvercooking) {
              if (shouldStartOvercooking) {
                newIsOvercooking = true;
                newOvercookTime = 0;
                // 오버쿡 시작 시 큐에 남아있는 SHAKE 명령어 제거
                _tcpService.removeShakeCommand(i);
                debugPrint('  - ${i + 1}번 바스켓 오버쿡 시작 → SHAKE_$i 큐에서 제거');
              } else if (!basket.isOutputting && !basket.isShaping) {
                // 꺼내기중/성형중이 아닐 때만 오버쿡 시간 증가 (흔들기중에는 계속 증가)
                newOvercookTime = basket.overcookTime + 1;
              }

              // 꺼내기중이어도 오버쿡 상태는 유지 (UI에 오버쿡 +mm:ss 표시)
              updated = true;

              // 오버쿡 퍼센트 체크 및 E_OUTPUT 명령어 추가 (AI 모드에서만)
              if (basket.selectedMenu != null && newIsOvercooking) {
                final totalCookTime =
                    basket.selectedMenu!.cookTime; // 총 조리시간 (초벌 포함)
                final overcookPercent =
                    ConfigService.getGlobalOvercookTimePercent();
                final overcookLimit =
                    ((totalCookTime * overcookPercent / 100).round()).clamp(
                      1,
                      totalCookTime,
                    );

                // 운영 모드에 따라 E_OUTPUT 명령어 추가
                final isProductionMode = ConfigService.isProductionMode();

                // 오버쿡 한계 도달 체크
                // 초벌에서 이미 오버쿡 한계를 넘긴 상태로 넘어올 수 있으므로 >= 로 체크
                // 조리 준수 모드에서도 1번 바스켓(i==0)은 OUTPUT 생성 (예외)
                if (newOvercookTime >= overcookLimit &&
                    (isProductionMode || i == 0)) {
                  // 비상정지 중에는 E_OUTPUT 추가하지 않음
                  // (복구 후 재수행 명령어와 순서 충돌 방지, 복구 후 타이머 틱에서 재추가됨)
                  if (_isEmergencyStopped) {
                    continue;
                  }

                  // 이미 꺼내기 중이면 이머전시 명령어를 추가하지 않음 (이미 실행 중)
                  // basket.isOutputting은 MOTION_START에서 설정되므로,
                  // OUTPUT_START를 받았을 때는 _tcpService.isBasketOutputting()으로 확인
                  if (basket.isOutputting ||
                      _tcpService.isBasketOutputting(i)) {
                    continue;
                  }

                  // MOVE 실행 중인 바스켓은 E_OUTPUT 생성 차단
                  // MOVE_MOTION_END 후 메뉴가 목적지로 넘어가므로, 빈 바스켓에 E_OUTPUT 실행 방지
                  if (basket.isMoving) {
                    continue;
                  }

                  final queueCommands = _tcpService.queueCommands;

                  // 성형 필요 여부 확인 (남은 시간 트리거가 있으면 성형 필요)
                  final needsShaping =
                      basket.selectedMenu!.shapeStartRemainingTime > 0;
                  final hasShapingCompleted = basket.hasShapingCompleted;

                  // 명령어 생성
                  // 생산량/AI 모드: 성형 미완료 시 E_SHAPING_OUTPUT, 완료 시 E_OUTPUT
                  // 조리 준수 모드 1번 바스켓: OUTPUT_0 (E_ 없음)
                  final String emergencyCommand;
                  if (!isProductionMode && i == 0) {
                    emergencyCommand = 'OUTPUT_0';
                  } else if (isProductionMode &&
                      needsShaping &&
                      !hasShapingCompleted) {
                    emergencyCommand = 'E_SHAPING_OUTPUT_$i';
                  } else {
                    emergencyCommand = 'E_OUTPUT_$i';
                  }

                  final basketNumber = i + 1;

                  // 큐에 이미 같은 명령어가 있는지 확인
                  final alreadyInQueue = queueCommands.contains(
                    emergencyCommand,
                  );

                  if (alreadyInQueue) {
                    // 이미 큐에 있으므로 추가하지 않음
                  } else {
                    // 기존 OUTPUT 명령어 제거 (같은 바스켓)
                    _tcpService.removeOutputCommand(i);
                    // 해당 바스켓의 SHAKE, SHAPING, MOVE 명령어 제거
                    _tcpService.removeShakeCommand(i);
                    if (i == 0) _tcpService.removeAllMoveCommands();
                    _tcpService.removeShapingCommand(i);

                    debugPrint(
                      '═══════════════════════════════════════════════════════',
                    );
                    debugPrint('🚨 오버쿡 한계 도달: 이머전시 명령어 추가');
                    debugPrint('  - 바스켓 번호: $basketNumber');
                    debugPrint('  - 메뉴: ${basket.selectedMenu?.name}');
                    debugPrint('  - 총 조리시간: $totalCookTime초');
                    debugPrint('  - 오버쿡 퍼센트: $overcookPercent%');
                    debugPrint('  - 오버쿡 한계: $overcookLimit초');
                    debugPrint('  - 현재 오버쿡 시간: $newOvercookTime초');
                    debugPrint('  - 운영 모드: AI 모드');
                    debugPrint(
                      '  - 성형 필요: $needsShaping (shapeStartRemainingTime: ${basket.selectedMenu!.shapeStartRemainingTime}초)',
                    );
                    debugPrint('  - 성형 완료됨: $hasShapingCompleted');
                    debugPrint('  - 선택된 명령어: $emergencyCommand');
                    debugPrint(
                      '═══════════════════════════════════════════════════════',
                    );

                    // E_OUTPUT_0가 추가되면 즉시 1번 바스켓의 이동 예정 상태 제거
                    // 긴급 꺼내기를 할 것이므로 이동 예정 상태를 유지할 필요 없음
                    // 연한 노란색(이동 예정) → 진한 노란색(일반 조리)으로 변경
                    if (i == 0 && emergencyCommand == 'E_OUTPUT_0') {
                      final currentPendingMoveTo =
                          _basketStates[0].pendingMoveTo;
                      if (currentPendingMoveTo != null) {
                        setState(() {
                          _basketStates[0] = _basketStates[0].copyWith(
                            clearPendingMoveTo: true,
                            isWaiting: false,
                            isArrivingSoon: false,
                          );

                          // MOVE 명령어 제거
                          _tcpService.removeAllMoveCommands();

                          // 목적지 바스켓의 예약 상태 해제
                          if (currentPendingMoveTo >= 2 &&
                              currentPendingMoveTo <= 6) {
                            final targetBasketIndex = currentPendingMoveTo - 1;
                            _basketStates[targetBasketIndex] =
                                _basketStates[targetBasketIndex].copyWith(
                                  isWaiting: false,
                                  isArrivingSoon: false,
                                );
                            debugPrint(
                              '  - $currentPendingMoveTo번 바스켓: 예약 상태 해제 (이동 예정 취소)',
                            );
                          }

                          // 모든 바스켓의 예약 상태 초기화
                          for (int j = 1; j < _basketStates.length; j++) {
                            _basketStates[j] = _basketStates[j].copyWith(
                              isWaiting: false,
                              isArrivingSoon: false,
                            );
                          }
                        });
                        debugPrint(
                          '  - 1번 바스켓 이머전시 명령어 추가: "$currentPendingMoveTo번으로 이동 예정" 상태 메시지 즉시 제거 (연한 노랑 → 진한 노랑)',
                        );
                      }
                    }

                    // 조리 준수 모드 1번 바스켓: 일반 큐, 생산량/AI 모드: 이머전시 큐
                    if (!isProductionMode && i == 0) {
                      _tcpService.sendMessage(emergencyCommand).then((result) {
                        if (result) {
                          debugPrint('  ✅ OUTPUT_0 큐 추가 성공 (조리 준수 모드)');
                        } else {
                          debugPrint('  ❌ OUTPUT_0 큐 추가 실패');
                        }
                      });
                    } else {
                      _tcpService.sendEmergencyMessage(emergencyCommand).then((
                        result,
                      ) {
                        if (result) {
                          debugPrint('  ✅ 이머전시 명령어 큐 맨 앞에 추가 성공');
                        } else {
                          debugPrint('  ❌ 이머전시 명령어 큐 추가 실패');
                        }
                      });
                    }
                  }
                } else if (newOvercookTime >= overcookLimit &&
                    !isProductionMode &&
                    i != 0) {
                  // 조리시간 준수 모드에서는 E_OUTPUT을 생성하지 않음 (1번 바스켓 제외)
                  debugPrint(
                    '  ℹ️  조리시간 준수 모드: E_OUTPUT 명령어 생성 안 함 (${i + 1}번 바스켓, 오버쿡 시간: $newOvercookTime초)',
                  );
                }
              }
            }

            // 성형 시작 트리거(남은 시간)를 놓쳤다면(남은 시간이 트리거보다 작아짐) SHAPING 명령만 제거
            if (basket.isCooking &&
                basket.cookRemainingTime > 0 &&
                basket.selectedMenu != null &&
                basket.selectedMenu!.shapeStartRemainingTime > 0 &&
                basket.cookRemainingTime <
                    basket.selectedMenu!.shapeStartRemainingTime &&
                !basket.isShaping) {
              // SHAPING/SHAPING2 명령 제거
              final queueCommands = _tcpService.queueCommands;
              final shapingCommand = 'SHAPING_$i';
              final shaping2Command = 'SHAPING2_$i';
              if (queueCommands.contains(shapingCommand) ||
                  queueCommands.contains(shaping2Command)) {
                debugPrint(
                  '  ⚠️  ${i + 1}번 바스켓 남은 ${basket.cookRemainingTime}초 - 성형 트리거(${basket.selectedMenu!.shapeStartRemainingTime}초) 경과: SHAPING 명령 제거 예정',
                );
              }
            }

            // 오버쿡 한계를 넘었을 때만 1번 바스켓의 이동 예정 상태 제거
            // (오버쿡 한계를 넘으면 MOVE를 실행하지 않고 바로 꺼내야 하므로)
            // 단, 이미 제거된 경우(pendingMoveTo == null)는 중복 체크하지 않음
            bool shouldRemovePendingMove = false;
            if (i == 0 &&
                newIsOvercooking &&
                !basket.isMoving &&
                basket.selectedMenu != null) {
              // 오버쿡 한계 계산
              final totalCookTime = basket.selectedMenu!.cookTime;
              final overcookPercent =
                  ConfigService.getGlobalOvercookTimePercent();
              final overcookLimit =
                  ((totalCookTime * overcookPercent / 100).round()).clamp(
                    1,
                    totalCookTime,
                  );

              // 오버쿡 한계를 넘었을 때만 MOVE 예약 제거
              if (newOvercookTime >= overcookLimit) {
                // 실제 상태를 확인 (basket이 아닌 _basketStates[0]를 확인)
                final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
                if (currentPendingMoveTo != null) {
                  shouldRemovePendingMove = true;
                  setState(() {
                    _basketStates[0] = _basketStates[0].copyWith(
                      clearPendingMoveTo: true,
                      isWaiting: false,
                      isArrivingSoon: false,
                    );
                    // MOVE 명령어 제거
                    _tcpService.removeAllMoveCommands();
                    // 모든 바스켓의 예약 상태 초기화 (단, 이미 이동 중이면 isArrivingSoon은 유지)
                    for (int j = 1; j < _basketStates.length; j++) {
                      if (!_basketStates[j].isArrivingSoon) {
                        _basketStates[j] = _basketStates[j].copyWith(
                          isWaiting: false,
                        );
                      }
                    }
                  });
                  debugPrint(
                    '  - 1번 바스켓 오버쿡 한계 도달: 이동 예정 상태 제거 (MOVE 실행 안 함, 연한 노랑 → 진한 노랑)',
                  );
                  debugPrint(
                    '    - 오버쿡 한계: $overcookLimit초, 현재 오버쿡 시간: $newOvercookTime초',
                  );
                  updated = true;
                }
              }
            }

            // 생산량/AI 모드: 1번 바스켓 조리 95% 이상이면 MOVE 예약 제거
            if (i == 0 &&
                !shouldRemovePendingMove &&
                !newIsOvercooking &&
                !ConfigService.isRecipeMode() &&
                basket.selectedMenu != null &&
                !basket.isMoving &&
                newCookTime > 0) {
              final totalCookTimeForCheck = basket.selectedMenu!.cookTime;
              final progressPercent = totalCookTimeForCheck > 0
                  ? ((totalCookTimeForCheck - newCookTime) /
                        totalCookTimeForCheck *
                        100)
                  : 100.0;
              if (progressPercent >= 95 &&
                  _basketStates[0].pendingMoveTo != null) {
                shouldRemovePendingMove = true;
                setState(() {
                  _tcpService.removeAllMoveCommands();
                  for (int j = 1; j < _basketStates.length; j++) {
                    _basketStates[j] = _basketStates[j].copyWith(
                      isWaiting: false,
                      isArrivingSoon: false,
                    );
                  }
                });
                debugPrint(
                  '  ℹ️  1번 바스켓 조리 ${progressPercent.toStringAsFixed(0)}%: MOVE 예약 제거 (생산량/AI 모드 95% 이상)',
                );
                updated = true;
              }
            }

            if (updated) {
              _basketStates[i] = basket.copyWith(
                isPreFrying: newIsPreFrying,
                isCooking: newIsCooking,
                preFryRemainingTime: newPreFryTime,
                cookRemainingTime: newCookTime,
                isOvercooking: newIsOvercooking,
                overcookTime: newOvercookTime,
                // 오버쿡 상태에서 이동 예정 상태 제거 시 pendingMoveTo도 null로 유지
                pendingMoveTo: shouldRemovePendingMove
                    ? null
                    : basket.pendingMoveTo,
              );

              // tcp_service에 바스켓 오버쿡 상태 업데이트 (명령 재수행 시 실시간 판단용)
              final needsShaping =
                  basket.selectedMenu?.shapeStartRemainingTime != null &&
                  basket.selectedMenu!.shapeStartRemainingTime > 0;
              _tcpService.updateBasketOvercookState(
                i,
                isOvercooking: newIsOvercooking,
                needsShaping: needsShaping,
                hasShapingCompleted: basket.hasShapingCompleted,
              );

              // 조리 시간이 끝나면 OUTPUT 명령어 자동 추가 (1~6번 바스켓만, 1번 바스켓은 제외하지 않음)
              if (cookTimeJustFinished && basket.selectedMenu != null) {
                final basketNumber = i + 1; // 바스켓 번호 (1~6)

                // 성형 필요 여부 확인 (남은 시간 트리거가 있으면 성형 필요)
                final needsShaping =
                    basket.selectedMenu!.shapeStartRemainingTime > 0;
                final hasShapingCompleted = basket.hasShapingCompleted;

                // 생산량/AI 모드: 성형 미완료 시 SHAPING_OUTPUT, 완료 시 OUTPUT
                // 레시피 모드: 성형 안 했어도 그냥 OUTPUT (정시 배출)
                final isProductionMode = ConfigService.isProductionMode();
                final String outputCommand =
                    (isProductionMode && needsShaping && !hasShapingCompleted)
                    ? 'SHAPING_OUTPUT_$i'
                    : 'OUTPUT_$i';

                // 큐에 이미 같은 명령어가 있는지 확인 (중복 방지)
                final queueCommands = _tcpService.queueCommands;
                final alreadyInQueue = queueCommands.contains(outputCommand);

                if (!alreadyInQueue) {
                  // OUTPUT 명령어 추가 시 해당 바스켓의 SHAKE, SHAPING 명령어 제거
                  _tcpService.removeShakeCommand(i);
                  _tcpService.removeShapingCommand(i);

                  debugPrint(
                    '═══════════════════════════════════════════════════════',
                  );
                  debugPrint('🍗 조리 완료: $outputCommand 명령어 자동 추가');
                  debugPrint('  - 바스켓 번호: $basketNumber');
                  debugPrint('  - 메뉴: ${basket.selectedMenu?.name}');
                  debugPrint(
                    '  - 운영 모드: ${ConfigService.getOperatingMode()} (생산량 기능: ${ConfigService.isProductionMode() ? "ON" : "OFF"})',
                  );
                  debugPrint(
                    '  - 성형 필요: $needsShaping (shapeStartRemainingTime: ${basket.selectedMenu!.shapeStartRemainingTime}초)',
                  );
                  debugPrint('  - 성형 완료됨: $hasShapingCompleted');
                  debugPrint('  - 전송할 명령어: $outputCommand');
                  debugPrint('  - SHAKE, SHAPING 명령어 제거됨');
                  if (_isEmergencyStopped)
                    debugPrint('  - 비상정지 중: 큐에 쌓이지만 전송 대기');
                  debugPrint(
                    '═══════════════════════════════════════════════════════',
                  );

                  _tcpService.sendMessage(outputCommand).then((result) {
                    if (result) {
                      debugPrint('  ✅ OUTPUT 명령어 큐 추가 성공');
                    } else {
                      debugPrint('  ❌ OUTPUT 명령어 큐 추가 실패 (중복 또는 기타 이유)');
                    }
                  });
                } else {
                  debugPrint(
                    '⚠️  OUTPUT 명령어 중복 방지: 큐에 이미 "$outputCommand" 명령어가 있음',
                  );
                }
              }
            }
          }
        }

        // ═══════════════════════════════════════════════════════
        // 🤖 AI 스마트 스케줄러 (AI 모드 전용)
        // 로봇이 유휴 상태일 때 곧 필요할 성형/흔들기를 미리 처리하여
        // 로봇의 노는 시간을 최소화
        // 성형: 최대 2분(120초) 전부터 선행 실행 (성형은 최대한 미리!)
        // 흔들기: 최대 30초 전부터 선행 실행
        // ═══════════════════════════════════════════════════════
        if (ConfigService.isProductionMode() &&
            ConfigService.isAiSchedulerEnabled()) {
          final isRobotIdle =
              !_tcpService.isRunning &&
              _tcpService.queueCommands.isEmpty &&
              _tcpService.getPendingCommands().isEmpty;

          if (isRobotIdle) {
            final shakeLookahead = ConfigService.getAiLookaheadSeconds();
            final shapingLookahead =
                ConfigService.getAiShapingLookaheadSeconds();
            String? bestCommand;
            int bestUrgency = 999999; // 조리 남은 시간 기준 (작을수록 급함)
            String bestReason = '';

            // ── 모든 바스켓의 예정 이벤트 수집 (충돌 감지용) ──
            // (secsUntilEvent, basketIndex, eventType)
            final List<(int, int, String)> upcomingEvents = [];
            for (int j = 0; j < _basketStates.length; j++) {
              final b = _basketStates[j];
              if (b.selectedMenu == null ||
                  !b.isCooking ||
                  b.cookRemainingTime <= 0)
                continue;
              if (b.isOutputting || b.isOvercooking) continue;

              final bCookRemaining = b.cookRemainingTime;
              final bTotalCookTime = b.selectedMenu!.cookTime;

              // OUTPUT 이벤트 (조리 완료)
              upcomingEvents.add((bCookRemaining, j, 'OUTPUT'));

              // INPUT 이벤트 (초벌 완료)
              if (b.isPreFrying && b.preFryRemainingTime > 0) {
                upcomingEvents.add((b.preFryRemainingTime, j, 'INPUT'));
              }

              // SHAPING 이벤트
              if (b.selectedMenu!.shapeStartRemainingTime > 0 &&
                  !b.isShaping &&
                  !b.hasShapingCompleted &&
                  bCookRemaining > b.selectedMenu!.shapeStartRemainingTime) {
                upcomingEvents.add((
                  bCookRemaining - b.selectedMenu!.shapeStartRemainingTime,
                  j,
                  'SHAPING',
                ));
              }

              // SHAKE 이벤트
              if (!b.isShaking) {
                final shakePercent = ConfigService.getGlobalShakeTimePercent();
                final shakeAt = ((bTotalCookTime * shakePercent / 100).round())
                    .clamp(1, bTotalCookTime);
                final elapsed = bTotalCookTime - bCookRemaining;
                if (elapsed < shakeAt) {
                  upcomingEvents.add((shakeAt - elapsed, j, 'SHAKE'));
                }
              }
            }

            for (int i = 0; i < _basketStates.length; i++) {
              final basket = _basketStates[i];
              if (basket.selectedMenu == null ||
                  !basket.isCooking ||
                  basket.cookRemainingTime <= 0)
                continue;
              if (basket.isOutputting || basket.isOvercooking) continue;

              final cookRemaining = basket.cookRemainingTime;
              final totalCookTime = basket.selectedMenu!.cookTime;

              // ── 성형 선행 스케줄링 (2분 전부터) ──
              // 조건: 남은 시간 2분 이내인 바스켓이 있을 때만 성형 선행 실행
              // 성형 안 한 것 중 조리 남은 시간이 가장 적은 바스켓 우선
              final hasUrgentBasket = _basketStates.any(
                (b) =>
                    b.selectedMenu != null &&
                    b.isCooking &&
                    b.cookRemainingTime > 0 &&
                    b.cookRemainingTime <= 120,
              );
              if (hasUrgentBasket &&
                  basket.selectedMenu!.shapeStartRemainingTime > 0 &&
                  !basket.isShaping &&
                  !basket.hasShapingCompleted &&
                  cookRemaining >
                      basket.selectedMenu!.shapeStartRemainingTime) {
                final secsUntilShaping =
                    cookRemaining -
                    basket.selectedMenu!.shapeStartRemainingTime;
                if (secsUntilShaping <= shapingLookahead &&
                    secsUntilShaping > 0) {
                  final shapingCmd = _getShapingCommand(i);
                  // 조리 남은 시간이 가장 적은 바스켓 우선 선택
                  if (!_tcpService.queueCommands.contains(shapingCmd) &&
                      cookRemaining < bestUrgency) {
                    bestCommand = shapingCmd;
                    bestUrgency = cookRemaining;
                    bestReason =
                        '${i + 1}번 바스켓 성형 (조리 남은 ${cookRemaining}초, 성형 트리거 ${secsUntilShaping}초 후 → 미리 실행, 2분이내 바스켓 있음)';
                  }
                }
              }

              // ── 흔들기 선행 스케줄링 (30초 전부터) ──
              // 흔들기 안 한 것 중 조리 남은 시간이 가장 적은 바스켓 우선
              if (!basket.isShaking && !_aiEarlyShakeBaskets.contains(i)) {
                final shakeTimePercent =
                    ConfigService.getGlobalShakeTimePercent();
                final shakeTime =
                    ((totalCookTime * shakeTimePercent / 100).round()).clamp(
                      1,
                      totalCookTime,
                    );
                final elapsedTime = totalCookTime - cookRemaining;

                if (elapsedTime < shakeTime) {
                  final secsUntilShake = shakeTime - elapsedTime;
                  if (secsUntilShake <= shakeLookahead && secsUntilShake > 0) {
                    final shakeCmd = 'SHAKE_$i';
                    // 조리 남은 시간이 가장 적은 바스켓 우선 선택
                    if (!_tcpService.queueCommands.contains(shakeCmd) &&
                        cookRemaining < bestUrgency) {
                      bestCommand = shakeCmd;
                      bestUrgency = cookRemaining;
                      bestReason =
                          '${i + 1}번 바스켓 흔들기 (조리 남은 ${cookRemaining}초, 흔들기 ${secsUntilShake}초 후 → 미리 실행)';
                    }
                  }
                }
              }
            }

            // 가장 급한 명령어 하나만 추가 (충돌 감지된 경우에만)
            if (bestCommand != null) {
              // SHAKE 선행 실행 시 추적 (정상 트리거에서 중복 방지)
              if (bestCommand.startsWith('SHAKE_')) {
                final idx = int.tryParse(bestCommand.split('_').last);
                if (idx != null) _aiEarlyShakeBaskets.add(idx);
              }
              _tcpService.sendMessage(bestCommand);
              debugPrint('  🤖 [AI 스케줄러] 선행 실행: $bestCommand → $bestReason');
            }
          }
        }

        // 수동 조리 튀김기 타이머 업데이트 (초벌과 조리 동시 진행)
        if (_manualFryerState.selectedMenu != null) {
          bool updated = false;
          int newPreFryTime = _manualFryerState.preFryRemainingTime;
          int newCookTime = _manualFryerState.cookRemainingTime;
          bool newIsPreFrying = _manualFryerState.isPreFrying;
          bool newIsCooking = _manualFryerState.isCooking;
          bool preFryJustCompleted = false;

          // 초벌 시간 감소
          if (_manualFryerState.isPreFrying &&
              _manualFryerState.preFryRemainingTime > 0) {
            newPreFryTime = _manualFryerState.preFryRemainingTime - 1;
            if (newPreFryTime == 0) {
              newIsPreFrying = false;
              preFryJustCompleted = true;
            }
            updated = true;
          }

          // 조리 시간 감소 (초벌과 동시에 진행)
          // 초벌이 완료되어도 조리는 계속 진행되어야 함
          bool shouldStartOvercooking = false;
          if (_manualFryerState.isCooking &&
              _manualFryerState.cookRemainingTime > 0) {
            newCookTime = _manualFryerState.cookRemainingTime - 1;
            if (newCookTime == 0) {
              newIsCooking = false;
              shouldStartOvercooking = true; // 오버쿡 모드 시작
            }
            updated = true;
          } else if (_manualFryerState.selectedMenu != null &&
              _manualFryerState.cookRemainingTime > 0) {
            // 조리 시간이 남아있는데 isCooking이 false인 경우 디버그
            final timestamp = DateTime.now().toString().substring(11, 19);
            debugPrint('[$timestamp] ⚠️  [타이머 디버그] 조리 타이머가 진행되지 않음');
            debugPrint('  - isCooking: ${_manualFryerState.isCooking}');
            debugPrint(
              '  - cookRemainingTime: ${_manualFryerState.cookRemainingTime}',
            );
            debugPrint('  - isPreFrying: ${_manualFryerState.isPreFrying}');
            debugPrint(
              '  - preFryRemainingTime: ${_manualFryerState.preFryRemainingTime}',
            );
          }

          // 초벌 완료 후 경과 시간 증가
          int newPreFryElapsedTime = _manualFryerState.preFryElapsedTime;
          if (!newIsPreFrying &&
              _manualFryerState.selectedMenu != null &&
              _manualFryerState.selectedMenu!.preFryTime > 0 &&
              newPreFryTime == 0) {
            newPreFryElapsedTime++;
            updated = true;
          }

          // 오버쿡 시간 증가 (조리 시간이 0이 되면 오버쿡 시작)
          int newOvercookTime = _manualFryerState.overcookTime;
          bool newIsOvercooking = _manualFryerState.isOvercooking;
          if (_manualFryerState.isOvercooking || shouldStartOvercooking) {
            if (shouldStartOvercooking) {
              newIsOvercooking = true;
              newOvercookTime = 0;
            } else {
              // 오버쿡 시간 증가
              newOvercookTime = _manualFryerState.overcookTime + 1;
            }
            updated = true;
          }

          if (updated) {
            _manualFryerState = _manualFryerState.copyWith(
              isPreFrying: newIsPreFrying,
              isCooking: newIsCooking,
              preFryRemainingTime: newPreFryTime,
              cookRemainingTime: newCookTime,
              isOvercooking: newIsOvercooking,
              overcookTime: newOvercookTime,
              preFryElapsedTime: newPreFryElapsedTime,
            );

            // 초벌 완료 시 처리 (바스켓1 상태와 무관하게 30초 메뉴면 딜레이 시작)
            if (preFryJustCompleted &&
                !_hasShownMoveDialog &&
                !_isEmergencyStopped) {
              final preFryTime =
                  _manualFryerState.selectedMenu?.preFryTime ?? 0;
              if (preFryTime <= 30) {
                // 초벌 30초 메뉴: 음성 재생 + 팝업 30초 딜레이 (바스켓1 상태 무관)
                SoundService.instance.playSeparateProduct();
                _preFryPopupDelay = 30;
                debugPrint(
                  '🔊 초벌 ${preFryTime}초 메뉴: 제품 분리 음성 재생, 팝업 30초 딜레이 시작',
                );
              } else if (_basketStates[0].isEmpty &&
                  !_basketStates[0].isUnavailable) {
                // 일반 메뉴: 바스켓1 비어있으면 즉시 팝업
                _shouldShowMoveDialog = true;
              }
            }

            // 팝업 딜레이 카운터 감소 (초벌 30초 메뉴용)
            if (_preFryPopupDelay > 0) {
              _preFryPopupDelay--;
              // 10초 경과(딜레이 20) 시 분리 음성 한 번 더 재생
              if (_preFryPopupDelay == 20) {
                SoundService.instance.playSeparateProduct();
                debugPrint('🔊 초벌 30초 메뉴: 제품 분리 음성 2차 재생 (10초 경과)');
              }
              if (_preFryPopupDelay == 0) {
                _preFryDelayDone = true; // 딜레이 완료 기록
                if (!_isEmergencyStopped &&
                    _basketStates[0].isEmpty &&
                    !_basketStates[0].isUnavailable &&
                    !_hasShownMoveDialog) {
                  _shouldShowMoveDialog = true;
                  _isDelayedPopup = true;
                  debugPrint('⏰ 초벌 30초 메뉴: 딜레이 완료 → 팝업 표시');
                } else {
                  debugPrint('⏰ 초벌 30초 메뉴: 딜레이 완료 → 바스켓1 사용 중, 이동 대기');
                }
              }
            }

            // 바스켓1이 비어있고 초벌 완료 상태이면 팝업 표시 (한 번만)
            if (!_isEmergencyStopped &&
                _preFryPopupDelay == 0 &&
                !_shouldShowMoveDialog &&
                !_manualFryerState.isEmpty &&
                !_manualFryerState.isPreFrying &&
                _manualFryerState.selectedMenu != null &&
                _basketStates[0].isEmpty &&
                !_basketStates[0].isUnavailable &&
                !_hasShownMoveDialog) {
              final preFryTime =
                  _manualFryerState.selectedMenu?.preFryTime ?? 0;
              if (preFryTime <= 30 && !_preFryDelayDone) {
                // 30초 메뉴인데 딜레이가 한번도 시작 안 됨 → 딜레이 시작
                SoundService.instance.playSeparateProduct();
                _preFryPopupDelay = 30;
                debugPrint('🔊 초벌 ${preFryTime}초 메뉴: 바스켓1 비워짐 → 딜레이 시작');
              } else {
                // 일반 메뉴 또는 30초 딜레이 이미 완료 → 바스켓1 비었으므로 즉시 팝업
                _shouldShowMoveDialog = true;
                if (_preFryDelayDone) {
                  _isDelayedPopup = true;
                  debugPrint('⏰ 초벌 30초 메뉴: 바스켓1 비워짐 → 팝업 표시');
                }
              }
            }
          }
        }

      });

      // 3초마다 Bridge로 바스켓 상태 전송
      _bridgeStatusTick++;
      if (_bridgeStatusTick % 3 == 0) {
        _bridgeStatusTick = 0;
        final baskets = _basketStates
            .asMap()
            .entries
            .map(
              (e) => {
                'index': e.key,
                'menu_name': e.value.selectedMenu?.name,
                'cook_remaining_sec': e.value.cookRemainingTime,
                'cook_total_sec': e.value.selectedMenu?.cookTime ?? 0,
                'overcook_sec': e.value.overcookTime,
                'is_cooking': e.value.selectedMenu != null && !e.value.isEmpty,
                'is_overcooking': e.value.isOvercooking,
                'is_shaping': e.value.isShaping,
                'is_shaking': e.value.isShaking,
                'is_outputting': e.value.isOutputting,
                'is_moving': e.value.pendingMoveTo != null,
                'is_empty': e.value.isEmpty,
              },
            )
            .toList();
        final fryers = <Map<String, dynamic>>[
          {
            'type': 'manual',
            'menu_name': _manualFryerState.selectedMenu?.name,
            'is_pre_frying': _manualFryerState.isPreFrying,
            'is_cooking': _manualFryerState.isCooking,
            'pre_fry_remaining_sec': _manualFryerState.preFryRemainingTime,
            'cook_remaining_sec': _manualFryerState.cookRemainingTime,
            'is_overcooking': _manualFryerState.isOvercooking,
            'overcook_sec': _manualFryerState.overcookTime,
            'is_empty': _manualFryerState.isEmpty,
          },
        ];
        final trays = _completeTrayStates
            .map(
              (t) => <String, dynamic>{
                'tray_index': t.trayNumber - 1,
                'menu_name': t.menu?.name,
                'sauce': t.sauce,
                'is_outputting': t.isOutputting,
                'is_empty': t.isEmpty,
              },
            )
            .toList();
        BridgeService.instance.sendStatus({
          'store_id': BridgeService.instance.storeId,
          'baskets': baskets,
          'fryers': fryers,
          'trays': trays,
          'queue': _tcpService.queueCommands,
          'pending': _tcpService.pendingCommandsList,
          'operating_mode': ConfigService.getOperatingMode(),
        });
        // 명령 로그 버퍼도 함께 플러시
        BridgeService.instance.flushCommandLogs();
      }
    });
  }

  /// 그립테스트 중인 바스켓이 있는지 확인
  bool get _isAnyBasketCleaning => _basketStates.any((b) => b.isCleaning);

  bool _isInputCommand(String? command) {
    final upper = command?.trim().toUpperCase();
    return upper != null && upper.startsWith('INPUT_');
  }

  bool get _hasInputCommandInFlight {
    return _tcpService.queueCommands.any(_isInputCommand) ||
        _tcpService.pendingCommandsList.any(_isInputCommand) ||
        _isInputCommand(_tcpService.currentExecutingCommand);
  }

  bool get _canAcceptMenuInput {
    return !_tcpService.isRunning &&
        !_tcpService.isProcessingQueue &&
        !_hasInputCommandInFlight;
  }

  void _onMenuSelected(MenuConfig menu) {
    // 그립테스트 중이면 메뉴 투입 차단
    if (_isAnyBasketCleaning) return;

    if (!_canAcceptMenuInput) {
      final screenSize = MediaQuery.of(context).size;
      final scale = screenSize.width < screenSize.height
          ? screenSize.width / 2560
          : screenSize.height / 1600;
      _showBasketBusyDialog(
        scale: scale,
        title: '조리 대기',
        message: '로봇이 다른 바스켓을\n처리 중입니다',
        subMessage: _waitingCommandSummary(),
      );
      return;
    }

    final targetBasketIndex = _findAvailableInputBasketIndex();
    if (targetBasketIndex == -1) {
      debugPrint('Menu input failed: no available basket.');
      return;
    }

    _assignMenuDirectlyToBasket(menu, targetBasketIndex);
  }

  int _findAvailableInputBasketIndex() {
    for (int i = 0; i < _basketStates.length; i++) {
      final basket = _basketStates[i];
      final hasQueuedInput =
          _tcpService.queueCommands.contains('INPUT_$i') ||
          _tcpService.pendingCommandsList.contains('INPUT_$i');
      if (basket.isEmpty && !basket.isUnavailable && !hasQueuedInput) {
        return i;
      }
    }
    return -1;
  }

  void _assignMenuDirectlyToBasket(MenuConfig menu, int basketIndex) {
    final basketNumber = basketIndex + 1;

    setState(() {
      _clearMoveReservationState();
      _basketStates[basketIndex] = BasketState(
        basketNumber: basketNumber,
        selectedMenu: menu,
        isPreFrying: false,
        isCooking: false,
        isWaiting: true,
        preFryRemainingTime: 0,
        cookRemainingTime: menu.cookTime,
        hasShakingCompleted: false,
        hasShapingCompleted: false,
      );

      _manualFryerState = FryerState();
      _hasShownMoveDialog = false;
      _preFryPopupDelay = 0;
      _preFryDelayDone = false;
    });

    final inputCommand = 'INPUT_$basketIndex';
    debugPrint(
      'Menu assigned: ${menu.name} -> basket $basketNumber, sending $inputCommand',
    );
    _tcpService.sendMessage(inputCommand);
  }

  void _clearMoveReservationState() {
    for (int i = 0; i < _basketStates.length; i++) {
      _basketStates[i] = _basketStates[i].copyWith(
        isWaiting: false,
        isMoving: false,
        isArrivingSoon: false,
        clearPendingMoveTo: true,
      );
    }
    _tcpService.removeAllMoveCommands();
  }

  void _showGripErrorDialog() {
    if (_isGripErrorDialogShowing) return;
    _isGripErrorDialogShowing = true;

    final screenSize = MediaQuery.of(context).size;
    final scale = screenSize.width < screenSize.height
        ? screenSize.width / 2560
        : screenSize.height / 1600;

    final motionEndReceived = _tcpService.lastCommandMotionEndReceived;
    final pendingCmd = _tcpService.reexecutionCommand;
    final readableCmd = pendingCmd != null
        ? (_tcpService.commandToReadable(pendingCmd.toUpperCase()) ??
              pendingCmd)
        : null;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final Set<int> completedSteps = {};
        bool busy = false;
        String status = '';

        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final shouldReexecute = pendingCmd != null && !motionEndReceived;

            Future<void> runStep(
              int num,
              String label,
              Future<void> Function() action,
            ) async {
              if (busy) return;
              setDialogState(() {
                busy = true;
                status = '$label 실행 중...';
              });
              try {
                await action();
                setDialogState(() {
                  completedSteps.add(num);
                  busy = false;
                  status = '$label 완료';
                });
              } catch (e) {
                setDialogState(() {
                  busy = false;
                  status = '$label 실패: $e';
                });
              }
            }

            Widget buildStepCard(
              int num,
              String label,
              IconData icon,
              Color color,
              Future<void> Function() action,
            ) {
              final isDone = completedSteps.contains(num);
              final prevDone = num == 1 || completedSteps.contains(num - 1);
              final canPress = prevDone && !busy && !isDone;
              return Expanded(
                child: GestureDetector(
                  onTap: canPress ? () => runStep(num, label, action) : null,
                  onLongPress: isDone
                      ? () {
                          setDialogState(() {
                            completedSteps.remove(num);
                          });
                        }
                      : null,
                  child: Container(
                    height: 180 * scale,
                    margin: EdgeInsets.symmetric(horizontal: 6 * scale),
                    decoration: BoxDecoration(
                      color: isDone
                          ? const Color(0xFFF0FDF4)
                          : canPress
                          ? Colors.white
                          : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(15 * scale),
                      border: Border.all(
                        color: isDone
                            ? const Color(0xFF22C55E)
                            : color.withValues(alpha: canPress ? 0.5 : 0.2),
                        width: 2 * scale,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 50 * scale,
                          height: 50 * scale,
                          decoration: BoxDecoration(
                            color: isDone
                                ? const Color(0xFF22C55E)
                                : color.withValues(alpha: canPress ? 1 : 0.3),
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: isDone
                                ? Icon(
                                    Icons.check,
                                    color: Colors.white,
                                    size: 30 * scale,
                                  )
                                : Text(
                                    '$num',
                                    style: TextStyle(
                                      fontSize: 28 * scale,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                          ),
                        ),
                        SizedBox(height: 10 * scale),
                        Icon(
                          icon,
                          color: isDone ? const Color(0xFF22C55E) : color,
                          size: 40 * scale,
                        ),
                        SizedBox(height: 8 * scale),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 26 * scale,
                            fontWeight: FontWeight.w600,
                            color: isDone
                                ? const Color(0xFF22C55E)
                                : const Color(0xFF334155),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            final allStepsDone = completedSteps.containsAll([1, 2, 3, 4]);

            return Dialog(
              backgroundColor: Colors.transparent,
              alignment: Alignment.center,
              child: Container(
                width: 1600 * scale,
                padding: EdgeInsets.all(50 * scale),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(30 * scale),
                  border: Border.all(
                    color: const Color(0xFFE74C3C),
                    width: 3 * scale,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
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
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.pan_tool_alt,
                          color: const Color(0xFFE74C3C),
                          size: 60 * scale,
                        ),
                        SizedBox(width: 15 * scale),
                        Text(
                          '그리퍼 에러 복구',
                          style: TextStyle(
                            fontSize: 56 * scale,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFFE74C3C),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 15 * scale),
                    Text(
                      '그리퍼가 바스켓을 잡지 못했습니다',
                      style: TextStyle(
                        fontSize: 30 * scale,
                        color: const Color(0xFF666666),
                      ),
                    ),
                    SizedBox(height: 20 * scale),
                    // 상태 바
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(
                        horizontal: 20 * scale,
                        vertical: 14 * scale,
                      ),
                      decoration: BoxDecoration(
                        color: busy
                            ? const Color(0xFFFFF7ED)
                            : status.contains('실패')
                            ? const Color(0xFFFEF2F2)
                            : status.isNotEmpty
                            ? const Color(0xFFF0FDF4)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12 * scale),
                      ),
                      child: Text(
                        status.isEmpty
                            ? '복구 단계를 순서대로 진행하세요 (${completedSteps.length}/4)'
                            : '$status (${completedSteps.length}/4)',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 26 * scale,
                          fontWeight: FontWeight.w600,
                          color: busy
                              ? const Color(0xFFD97706)
                              : status.contains('실패')
                              ? const Color(0xFFDC2626)
                              : status.isNotEmpty
                              ? const Color(0xFF16A34A)
                              : const Color(0xFF334155),
                        ),
                      ),
                    ),
                    SizedBox(height: 20 * scale),
                    // 복구 단계 카드 (가로 4개)
                    Row(
                      children: [
                        buildStepCard(
                          1,
                          '그리퍼 열기',
                          Icons.pan_tool_alt,
                          const Color(0xFFA855F7),
                          () async {
                            await _tcpService.controlGripper('open_1');
                            await Future.delayed(
                              const Duration(milliseconds: 500),
                            );
                          },
                        ),
                        buildStepCard(
                          2,
                          '교시 시작',
                          Icons.open_with,
                          const Color(0xFF8B5CF6),
                          () async {
                            await _tcpService.startDirectTeach();
                          },
                        ),
                        buildStepCard(
                          3,
                          '교시 완료',
                          Icons.done,
                          const Color(0xFF10B981),
                          () async {
                            await _tcpService.stopDirectTeach();
                          },
                        ),
                        buildStepCard(
                          4,
                          '스크립트 실행',
                          Icons.play_circle_outline,
                          const Color(0xFF06B6D4),
                          () async {
                            await _tcpService.runScript();
                            await Future.delayed(const Duration(seconds: 1));
                            sendTrayStatusToRobot();
                          },
                        ),
                      ],
                    ),
                    if (readableCmd != null) ...[
                      SizedBox(height: 20 * scale),
                      Container(
                        width: double.infinity,
                        padding: EdgeInsets.symmetric(
                          horizontal: 20 * scale,
                          vertical: 14 * scale,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF7ED),
                          borderRadius: BorderRadius.circular(12 * scale),
                          border: Border.all(
                            color: const Color(
                              0xFFE65100,
                            ).withValues(alpha: 0.4),
                            width: 2 * scale,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: const Color(0xFFE65100),
                              size: 32 * scale,
                            ),
                            SizedBox(width: 12 * scale),
                            Text(
                              '중단된 명령 : ',
                              style: TextStyle(
                                fontSize: 28 * scale,
                                color: const Color(0xFFE65100),
                              ),
                            ),
                            Text(
                              readableCmd,
                              style: TextStyle(
                                fontSize: 32 * scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFFE65100),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    SizedBox(height: 20 * scale),
                    // 명령 진행 버튼
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 100 * scale,
                            child: ElevatedButton.icon(
                              onPressed: (allStepsDone && shouldReexecute)
                                  ? () {
                                      _tcpService.setRunningState(false);
                                      _tcpService.reexecutePendingCommand();
                                      _tcpService.clearCollisionState();
                                      _isGripErrorDialogShowing = false;
                                      Navigator.of(ctx).pop();
                                    }
                                  : null,
                              icon: Icon(Icons.replay, size: 30 * scale),
                              label: Text(
                                '중단된 명령 재수행',
                                style: TextStyle(
                                  fontSize: 32 * scale,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFFF5722),
                                foregroundColor: Colors.white,
                                disabledBackgroundColor: const Color(
                                  0xFFE0E0E0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    15 * scale,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: 12 * scale),
                        Expanded(
                          child: SizedBox(
                            height: 100 * scale,
                            child: ElevatedButton.icon(
                              onPressed: allStepsDone
                                  ? () {
                                      _tcpService.setRunningState(false);
                                      _tcpService.clearCollisionState(
                                        clearReexecution: true,
                                      );
                                      _tcpService.processQueue();
                                      _isGripErrorDialogShowing = false;
                                      Navigator.of(ctx).pop();
                                    }
                                  : null,
                              icon: Icon(Icons.skip_next, size: 30 * scale),
                              label: Text(
                                '다음 명령 수행',
                                style: TextStyle(
                                  fontSize: 32 * scale,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF22C55E),
                                foregroundColor: Colors.white,
                                disabledBackgroundColor: const Color(
                                  0xFFE0E0E0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    15 * scale,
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
      },
    ).then((_) {
      _isGripErrorDialogShowing = false;
    });
  }

  // 매크로용 메뉴 찾기 (순살 허니, 한마리 간장)
  Future<void> _loadHoneyMenu() async {
    try {
      final menus = await MenuConfigRepository.getMenus();
      // 순살 허니 메뉴 찾기
      _honeyMenu = menus.firstWhere(
        (menu) => menu.name.contains('순살') && menu.name.contains('허니'),
        orElse: () => menus.first,
      );
      debugPrint('✅ 순살 허니 메뉴 찾음: ${_honeyMenu?.name}');

      // 콤보 허니 메뉴 찾기 (매크로 기본 메뉴)
      _ganjangMenu = menus.firstWhere(
        (menu) => menu.name.contains('콤보') && menu.name.contains('허니'),
        orElse: () => menus.first,
      );
      debugPrint('✅ 콤보 허니 메뉴 찾음: ${_ganjangMenu?.name}');

      // 테스트 메뉴 찾기
      try {
        _testMenu = menus.firstWhere((menu) => menu.name.contains('테스트'));
        debugPrint(
          '✅ 테스트 메뉴 찾음: ${_testMenu?.name} (초벌${_testMenu?.preFryTime}s 조리${_testMenu?.cookTime}s 성형${_testMenu?.shapeStartRemainingTime}s)',
        );
      } catch (_) {
        debugPrint('⚠️  테스트 메뉴를 찾을 수 없습니다.');
      }

      // 순차 매크로용 메뉴 목록 (테스트 제외)
      _sequentialMenus = menus.where((m) => !m.name.contains('테스트')).toList();
      debugPrint('✅ 순차 매크로 메뉴 ${_sequentialMenus.length}개 로드');
    } catch (e) {
      debugPrint('⚠️  매크로 메뉴 찾기 실패: $e');
    }
  }

  /// 스크립트/매크로 실행 전 로봇 상태 사전체크.
  /// 로봇 포트 미연결 또는 로봇 비활성화 시 안내 팝업 표시 후 false 반환.
  Future<bool> _checkRobotReadyOrShowDialog() async {
    final tcp = TcpService.instance;
    final issues = <String>[];

    if (!tcp.isRobotConnected) {
      issues.add('로봇 명령어 포트가 연결되지 않았습니다.\n→ 로봇 전원 및 네트워크를 확인하고 포트를 연결해주세요.');
    }
    if (!tcp.isRobotEnabled) {
      issues.add('로봇이 활성화되지 않았습니다.\n→ 설정 페이지에서 로봇 활성화를 먼저 진행해주세요.');
    }

    if (issues.isEmpty) return true;

    if (!mounted) return false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Color(0xFFF39C12),
              size: 36,
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                '로봇 상태 확인 필요',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '매크로를 실행하려면 아래 조건을 먼저 충족해주세요:',
              style: TextStyle(fontSize: 18, color: Color(0xFF555555)),
            ),
            const SizedBox(height: 16),
            ...issues.map(
              (issue) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.cancel,
                      color: Color(0xFFE74C3C),
                      size: 22,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        issue,
                        style: const TextStyle(fontSize: 18, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              '확인',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    return false;
  }

  // 공통 매크로 시작 함수 (시간을 파라미터로 받음)
  void _startMacroCommon({
    required int durationMinutes,
    MenuConfig? overrideMenu,
  }) {
    if (_isMacroRunning) {
      debugPrint('⚠️  매크로가 이미 실행 중입니다.');
      return;
    }

    final menu = overrideMenu ?? _ganjangMenu;
    if (menu == null) {
      debugPrint('❌ 매크로 메뉴를 찾을 수 없습니다.');
      return;
    }

    // 상태 초기화
    _isMacroRunning = true;
    _macroStartTime = DateTime.now();

    _macroService.setMacroRunning(true, startTime: _macroStartTime);

    final durationLabel = durationMinutes >= 60
        ? '${durationMinutes ~/ 60}시간'
        : '${durationMinutes}분';
    debugPrint('🚀 $durationLabel 매크로 시작: ${menu.name} (조리 ${menu.cookTime}초)');

    // 매크로 시작 시 즉시 메뉴 넣기 (수동조리튀김기가 비어있으면)
    if (_manualFryerState.isEmpty) {
      _onMenuSelected(menu);
      debugPrint('📝 $durationLabel 매크로: ${menu.name} 메뉴 즉시 추가');
    }

    // 매크로 체크 타이머 시작 (1초마다 체크)
    _macroTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isMacroRunning) {
        timer.cancel();
        return;
      }

      final elapsed = DateTime.now().difference(_macroStartTime!);

      // 지정된 시간 경과 시 매크로 종료
      if (elapsed.inMinutes >= durationMinutes) {
        _stopMacro();
        return;
      }

      _macroService.updateRemainingTime();

      // 팝업이 열려있으면 autoConfirm 타이머에 맡기고 대기
      if (_isDialogOpen) {
        return;
      }

      // 수동조리튀김기가 비어있으면 메뉴 넣기
      if (_manualFryerState.isEmpty) {
        _onMenuSelected(menu);
        debugPrint('📝 $durationLabel 매크로: ${menu.name} 메뉴 추가');
      }
    });
  }

  // 1시간 매크로 시작
  void _startMacro() {
    _macroService.setDuration(60);
    _startMacroCommon(durationMinutes: 60);
  }

  // 매크로 중지
  void _stopMacro() {
    if (!_isMacroRunning) return;

    _isMacroRunning = false;
    _macroTimer?.cancel();
    _macroTimer = null;
    _macroStartTime = null;
    _customMacroDelayTimer?.cancel();
    _customMacroDelayTimer = null;

    // MacroService에 상태 알림
    _macroService.setMacroRunning(false);

    debugPrint('🛑 매크로 중지');
  }

  // 매크로 상태 가져오기 (외부 접근용)
  bool get isMacroRunning => _isMacroRunning;

  // 매크로 시작/중지 토글 (외부 접근용)
  void toggleMacro() async {
    if (_isMacroRunning) {
      _stopMacro();
    } else {
      // 매크로 시작 전 로봇 상태 사전체크
      final ready = await _checkRobotReadyOrShowDialog();
      if (!ready) return;
      _startMacro();
    }
  }

  // 테스트 매크로 시작 (테스트 메뉴 × 60마리, 초벌30s 조리5분 성형2분)
  void _startTestMacro() {
    if (_testMenu == null) {
      debugPrint('❌ 테스트 메뉴를 찾을 수 없습니다.');
      return;
    }
    // 테스트 매크로 방식으로 60마리 카운트 기반 실행
    _customMacroLabel = '테스트 매크로';
    _startCustomMacro([_testMenu!.name], 60);
  }

  // 30분 매크로 시작/중지 토글 (외부 접근용)
  void toggleTestMacro() async {
    if (_isMacroRunning) {
      _stopMacro();
    } else {
      // 매크로 시작 전 로봇 상태 사전체크
      final ready = await _checkRobotReadyOrShowDialog();
      if (!ready) return;
      _startTestMacro();
    }
  }

  // 30분 매크로 상태 가져오기
  bool get isTestMacroRunning => _isMacroRunning;

  // 순차 메뉴 매크로 시작 (3시간, 매번 다른 메뉴)
  void _startSequentialMacro() {
    if (_sequentialMenus.isEmpty) {
      debugPrint('❌ 순차 매크로: 사용 가능한 메뉴가 없습니다.');
      return;
    }

    _isMacroRunning = true;
    _macroStartTime = DateTime.now();
    _sequentialMenuIndex = 0;

    _macroService.setDuration(180);
    _macroService.setMacroRunning(true, startTime: _macroStartTime);

    debugPrint('🚀 순차 매크로 시작: ${_sequentialMenus.length}개 메뉴 순환');

    // 즉시 첫 메뉴 넣기
    if (_manualFryerState.isEmpty) {
      final menu =
          _sequentialMenus[_sequentialMenuIndex % _sequentialMenus.length];
      _onMenuSelected(menu);
      debugPrint(
        '📝 순차 매크로: [${_sequentialMenuIndex + 1}/${_sequentialMenus.length}] ${menu.name}',
      );
      _sequentialMenuIndex++;
    }

    _macroTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isMacroRunning) {
        timer.cancel();
        return;
      }

      final elapsed = DateTime.now().difference(_macroStartTime!);
      if (elapsed.inMinutes >= 180) {
        _stopMacro();
        return;
      }

      _macroService.updateRemainingTime();

      // 팝업이 열려있으면 autoConfirm 타이머에 맡기고 대기
      if (_isDialogOpen) {
        return;
      }

      // 수동조리튀김기가 비어있으면 다음 메뉴 넣기
      if (_manualFryerState.isEmpty) {
        final menu =
            _sequentialMenus[_sequentialMenuIndex % _sequentialMenus.length];
        _onMenuSelected(menu);
        debugPrint(
          '📝 순차 매크로: [${(_sequentialMenuIndex % _sequentialMenus.length) + 1}/${_sequentialMenus.length}] ${menu.name}',
        );
        _sequentialMenuIndex++;
      }
    });
  }

  // 순차 매크로 토글
  void toggleSequentialMacro() async {
    if (_isMacroRunning) {
      _stopMacro();
    } else {
      final ready = await _checkRobotReadyOrShowDialog();
      if (!ready) return;
      _startSequentialMacro();
    }
  }

  // 커스텀/테스트 매크로 시작 (고정 메뉴 순서 × N사이클, 초벌 완료 후 5초 딜레이)
  void _startCustomMacro(List<String> menuNames, int cycles) {
    _customMacroMenuNames = menuNames;
    _customMacroIndex = 0;
    _customMacroTotalCount = menuNames.length * cycles;

    _isMacroRunning = true;
    _macroStartTime = DateTime.now();

    _macroService.setDuration(180);
    _macroService.setMacroRunning(true, startTime: _macroStartTime);

    debugPrint(
      '🚀 $_customMacroLabel 시작: ${menuNames.length}개 메뉴 × ${cycles}사이클 = $_customMacroTotalCount회',
    );
    for (int i = 0; i < menuNames.length; i++) {
      debugPrint('  ${i + 1}. ${menuNames[i]}');
    }

    // 즉시 첫 메뉴 넣기
    if (_manualFryerState.isEmpty) {
      _inputNextCustomMacroMenu();
    }

    _macroTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isMacroRunning) {
        timer.cancel();
        return;
      }

      // 전체 투입 완료 체크
      if (_customMacroIndex >= _customMacroTotalCount &&
          _manualFryerState.isEmpty) {
        debugPrint('✅ $_customMacroLabel 완료: $_customMacroTotalCount회 투입 완료');
        _stopMacro();
        return;
      }

      _macroService.updateRemainingTime();

      // 팝업이 열려있으면 autoConfirm에 맡기고 대기
      if (_isDialogOpen) return;

      // 딜레이 타이머 동작 중이면 대기
      if (_customMacroDelayTimer != null) return;

      // 수동조리튀김기가 비어있고 아직 투입할 메뉴가 남아있으면 5초 후 다음 메뉴
      if (_manualFryerState.isEmpty &&
          _customMacroIndex < _customMacroTotalCount) {
        // 첫 투입이 아니면 5초 딜레이
        if (_customMacroIndex > 0) {
          debugPrint('⏳ $_customMacroLabel: 5초 대기 후 다음 메뉴 투입...');
          _customMacroDelayTimer = Timer(const Duration(seconds: 5), () {
            _customMacroDelayTimer = null;
            if (_isMacroRunning &&
                _manualFryerState.isEmpty &&
                _customMacroIndex < _customMacroTotalCount) {
              _inputNextCustomMacroMenu();
            }
          });
        }
      }
    });
  }

  void _inputNextCustomMacroMenu() {
    if (_customMacroIndex >= _customMacroTotalCount) return;
    final menuName =
        _customMacroMenuNames[_customMacroIndex % _customMacroMenuNames.length];

    // 메뉴 이름으로 MenuConfig 찾기 (순차 메뉴 + 테스트 메뉴)
    MenuConfig? menu = _sequentialMenus.cast<MenuConfig?>().firstWhere(
      (m) => m!.name == menuName,
      orElse: () => null,
    );
    // 순차 메뉴에 없으면 테스트 메뉴 확인
    if (menu == null && _testMenu != null && _testMenu!.name == menuName) {
      menu = _testMenu;
    }

    if (menu != null) {
      _onMenuSelected(menu);
      debugPrint(
        '📝 $_customMacroLabel: [${_customMacroIndex + 1}/$_customMacroTotalCount] ${menu.name}',
      );
      _customMacroIndex++;
    } else {
      debugPrint('❌ $_customMacroLabel: 메뉴 "$menuName"을 찾을 수 없습니다. 건너뜁니다.');
      _customMacroIndex++;
    }
  }

  // 커스텀 매크로 토글
  void toggleCustomMacro(List<String> menuNames, int cycles) async {
    if (_isMacroRunning) {
      _stopMacro();
    } else {
      final ready = await _checkRobotReadyOrShowDialog();
      if (!ready) return;
      _customMacroLabel = '커스텀 매크로';
      _startCustomMacro(menuNames, cycles);
    }
  }

  void _cancelPreFryerMenu() {
    // 초벌 완료 팝업이 열려있으면 닫기
    if (_shouldShowMoveDialog) {
      _shouldShowMoveDialog = false;
      _hasShownMoveDialog = false;
    }

    // 수동 조리 튀김기 상태 초기화 (파이썬 프로젝트와 동일)
    setState(() {
      _manualFryerState = FryerState();
      // 팝업 표시 플래그도 리셋
      _hasShownMoveDialog = false;
      _preFryPopupDelay = 0;
      _isDelayedPopup = false;
      _preFryDelayDone = false;
    });

    debugPrint('✅ 초벌 취소: 수동 조리 튀김기 상태 초기화');
  }

  // 튀김기 청소 시작
  void _onCleanUp(int basketIndex) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final command = 'CLEAN_UP_$basketIndex';
    debugPrint('[$timestamp] 🧹 튀김기 청소 요청: ${basketIndex + 1}번 바스켓 → $command');
    LogService.instance.info('튀김기 청소 요청: ${basketIndex + 1}번 바스켓 → $command');
    _tcpService.sendMessage(command);
  }

  // 청소 끝 확인
  void _onCleanEnd(int basketIndex) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    final command = 'CLEAN_DOWN_$basketIndex';
    debugPrint('[$timestamp] 🧹 청소 끝 확인: ${basketIndex + 1}번 바스켓 → $command');
    LogService.instance.info('청소 끝 확인: ${basketIndex + 1}번 바스켓 → $command');
    _tcpService.sendMessage(command);
    setState(() {
      _basketStates[basketIndex] = _basketStates[basketIndex].copyWith(
        isCleaning: false,
        isCleaningDone: false,
      );
    });
  }

  String _waitingCommandSummary() {
    final entries = <String>[];
    final seenCommands = <String>{};

    void addCommand(String label, String? command) {
      final normalized = command?.trim().toUpperCase();
      if (normalized == null || normalized.isEmpty) return;
      if (!seenCommands.add(normalized)) return;

      final readable = _tcpService.commandToReadable(normalized) ?? normalized;
      entries.add('$label: $readable');
    }

    addCommand('수행 중', _tcpService.currentExecutingCommand);
    addCommand('재수행 대기', _tcpService.reexecutionCommand);
    for (final command in _tcpService.queueCommands) {
      addCommand('대기', command);
    }
    for (final command in _tcpService.pendingCommandList) {
      addCommand('응답 대기', command);
    }

    if (entries.isEmpty) {
      return '대기 중인 명령어와 수행 중인 명령어가 없어야 합니다';
    }

    final visibleEntries = entries.take(4).join('\n');
    final hiddenCount = entries.length - 4;
    final hiddenText = hiddenCount > 0 ? '\n외 $hiddenCount개' : '';
    return '기다릴 명령어 (${entries.length}개)\n$visibleEntries$hiddenText';
  }

  void _onBasketCardTap(int basketIndex) {
    final basket = _basketStates[basketIndex];
    final basketNumber = basketIndex + 1;

    // scale 계산 (초벌 팝업과 동일)
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;
    final effectiveHeight = isPortrait ? screenWidth : screenHeight;
    final widthScale = effectiveWidth / targetWidth;
    final heightScale = effectiveHeight / targetHeight;
    final scale = widthScale < heightScale ? widthScale : heightScale;

    // 로봇이 해당 바스켓에 대해 물리적 동작 중이거나 예약된 상태면 불가
    // MOVE_MOTION_END ~ MOVE_END 사이: 타겟 바스켓도 비우기 차단
    //   (바스켓1이 isUnavailable이고 pendingMoveTo가 이 바스켓이면 로봇팔 복귀 중)
    final isMoveReturning =
        basketIndex > 0 &&
        _basketStates[0].isUnavailable &&
        _basketStates[0].pendingMoveTo == basketIndex + 1;
    final isBasketBusy =
        basket.isOutputting ||
        basket.isShaking ||
        basket.isShaping ||
        basket.isMoving ||
        basket.isArrivingSoon ||
        basket.isWaiting ||
        isMoveReturning;
    final hasAnyCommand =
        _tcpService.queueLength > 0 ||
        _tcpService.pendingCommandCount > 0 ||
        _tcpService.currentExecutingCommand != null;
    final canSetBasketUnavailable =
        basket.isEmpty &&
        !basket.isUnavailable &&
        !isBasketBusy &&
        !hasAnyCommand &&
        !_tcpService.isRunning;
    final canReleaseBasketUnavailable =
        basket.isEmpty &&
        basket.isUnavailable &&
        !isBasketBusy &&
        !hasAnyCommand &&
        !_tcpService.isRunning;
    final canClearBasketMenu =
        !basket.isEmpty &&
        !isBasketBusy &&
        !hasAnyCommand &&
        !_tcpService.isRunning;

    // busy 상태일 때 안내 팝업
    if (!basket.isEmpty && isBasketBusy) {
      String busyMessage;
      String busySubMessage;
      if (basket.isOutputting) {
        busyMessage = '꺼내기 진행 중입니다';
        busySubMessage = '작업 완료 후 다시 시도해주세요';
      } else if (basket.isShaping) {
        busyMessage = '성형 진행 중입니다';
        busySubMessage = '작업 완료 후 다시 시도해주세요';
      } else if (basket.isShaking) {
        busyMessage = '흔들기 진행 중입니다';
        busySubMessage = '작업 완료 후 다시 시도해주세요';
      } else if (basket.isMoving ||
          (basketIndex == 0 && _tcpService.isMoveSentToRobot)) {
        final targetBasket = _basketStates[0].pendingMoveTo;
        final targetText = targetBasket != null
            ? '$targetBasket번 바스켓'
            : '다른 바스켓';
        busyMessage = '$targetText(으)로\n이동 중입니다';
        busySubMessage = '이동 완료 후 해당 바스켓에서 꺼내주세요';
      } else if (isMoveReturning) {
        busyMessage = '로봇팔이 복귀 중입니다';
        busySubMessage = '잠시 후 다시 시도해주세요';
      } else {
        busyMessage = '작업 진행 중입니다';
        busySubMessage = '작업 완료 후 다시 시도해주세요';
      }
      _showBasketBusyDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: busyMessage,
        subMessage: busySubMessage,
      );
      return;
    }

    // 1번 바스켓은 사용불가 설정 불가, 메뉴 비우기만 가능
    if (basketIndex == 0) {
      // MOVE가 전송된 상태면 안내 팝업
      if (!basket.isEmpty && _tcpService.isMoveSentToRobot) {
        final targetBasket = basket.pendingMoveTo;
        final targetText = targetBasket != null
            ? '$targetBasket번 바스켓'
            : '다른 바스켓';
        _showBasketBusyDialog(
          scale: scale,
          title: '$basketNumber번 바스켓',
          message: '$targetText(으)로\n이동 중입니다',
          subMessage: '이동 완료 후 해당 바스켓에서 꺼내주세요',
        );
        return;
      }
      if (!basket.isEmpty && !canClearBasketMenu) {
        _showBasketBusyDialog(
          scale: scale,
          title: '$basketNumber번 바스켓',
          message: '명령어가 모두 끝난 뒤\n메뉴를 비울 수 있습니다',
          subMessage: _waitingCommandSummary(),
        );
        return;
      }
      if (canClearBasketMenu) {
        final menuName = basket.selectedMenu?.displayName ?? '알 수 없음';
        _showBasketConfirmDialog(
          scale: scale,
          title: '$basketNumber번 바스켓',
          message: '$menuName\n메뉴를 비우시겠습니까?',
          subMessage: '(수동으로 초벌을 제거한 경우)',
          confirmText: '메뉴 비우기',
          confirmColor: const Color(0xFFf59e0b),
          onConfirm: () {
            // 1번 바스켓 메뉴 비우기 → MOVE는 모두 제거 + 1번 관련 잔여 명령어 전부 제거
            _tcpService.removeAllMoveCommands();
            _tcpService.removeAllCommandsForBasket(0);
            setState(() {
              // 이동 예약 대상 바스켓 해제
              final pendingTo = _basketStates[0].pendingMoveTo;
              if (pendingTo != null && pendingTo >= 2 && pendingTo <= 6) {
                _basketStates[pendingTo - 1] = _basketStates[pendingTo - 1]
                    .copyWith(isWaiting: false, isArrivingSoon: false);
              }
              _basketStates[0] = BasketState(basketNumber: basketNumber);
              // 초벌 완료 팝업 플래그 리셋 (재투입 시 팝업 정상 표시)
              _hasShownMoveDialog = false;
              _preFryPopupDelay = 0;
              _preFryDelayDone = false;
            });
            debugPrint(
              '🗑️ 1번 바스켓: 메뉴 비우기 (수동) - ${basket.selectedMenu?.name}',
            );
          },
        );
      }
      return;
    }

    if (canSetBasketUnavailable) {
      // 빈 바스켓 → 사용불가로 변경
      _showBasketConfirmDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '이 바스켓을 사용불가로\n설정하시겠습니까?',
        subMessage: '(바스켓을 빼야 할 경우)',
        confirmText: '사용불가 설정',
        confirmColor: const Color(0xFFef4444), // 빨간색
        onConfirm: () {
          setState(() {
            _basketStates[basketIndex] = BasketState(
              basketNumber: basketNumber,
              isUnavailable: true,
            );
          });
          debugPrint('🔒 $basketNumber번 바스켓: 사용불가로 설정 (수동)');
        },
      );
    } else if (basket.isEmpty && !basket.isUnavailable) {
      _showBasketBusyDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '명령어가 모두 끝난 뒤\n사용정지를 설정할 수 있습니다',
        subMessage: _waitingCommandSummary(),
      );
    } else if (basket.isUnavailable && canReleaseBasketUnavailable) {
      // 사용불가 바스켓 → 사용가능으로 복원
      _showBasketConfirmDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '이 바스켓을 다시\n사용 가능으로 변경하시겠습니까?',
        confirmText: '사용가능 설정',
        confirmColor: const Color(0xFF22c55e), // 초록색
        onConfirm: () {
          setState(() {
            _basketStates[basketIndex] = BasketState(
              basketNumber: basketNumber,
              isUnavailable: false,
            );
          });
          debugPrint('🔓 $basketNumber번 바스켓: 사용가능으로 복원 (수동)');
          // 1번 바스켓에 메뉴가 있으면 MOVE 명령어 재평가
          if (!_basketStates[0].isEmpty) {
            _checkAndAddMoveCommand();
          }
        },
      );
    } else if (basket.isUnavailable) {
      _showBasketBusyDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '명령어가 모두 끝난 뒤\n사용가능으로 변경할 수 있습니다',
        subMessage: _waitingCommandSummary(),
      );
    } else if (canClearBasketMenu) {
      // 메뉴가 있는 바스켓 → 메뉴 비우기 (동작 중이면 불가)
      final menuName = basket.selectedMenu?.displayName ?? '알 수 없음';
      _showBasketConfirmDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '$menuName\n메뉴를 비우시겠습니까?',
        subMessage: '(고장으로 바스켓을 수동 제거할 경우)',
        confirmText: '메뉴 비우기',
        confirmColor: const Color(0xFFf59e0b), // 주황색
        onConfirm: () {
          // 해당 바스켓 관련 모든 잔여 명령어를 큐/pending에서 통째로 제거
          _tcpService.removeAllCommandsForBasket(basketIndex);
          setState(() {
            _basketStates[basketIndex] = BasketState(
              basketNumber: basketNumber,
            );
          });
          debugPrint(
            '🗑️ $basketNumber번 바스켓: 메뉴 비우기 (수동) - ${basket.selectedMenu?.name}',
          );
        },
      );
    } else if (!basket.isEmpty) {
      _showBasketBusyDialog(
        scale: scale,
        title: '$basketNumber번 바스켓',
        message: '명령어가 모두 끝난 뒤\n메뉴를 비울 수 있습니다',
        subMessage: _waitingCommandSummary(),
      );
    }
  }

  /// 바스켓 busy 안내 팝업 (확인 버튼만)
  void _showBasketBusyDialog({
    required double scale,
    required String title,
    required String message,
    required String subMessage,
  }) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: 1000 * scale,
          padding: EdgeInsets.all(60 * scale),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(30 * scale),
            border: Border.all(
              color: const Color(0xFF000000),
              width: 3 * scale,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF000000).withValues(alpha: 0.25),
                blurRadius: 20 * scale,
                spreadRadius: 5 * scale,
                offset: Offset(0, 5 * scale),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 72 * scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * scale,
                ),
              ),
              SizedBox(height: 30 * scale),
              Container(
                height: 2 * scale,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * scale),
              ),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 53 * scale,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF333333),
                ),
              ),
              SizedBox(height: 15 * scale),
              Text(
                subMessage,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 38 * scale,
                  color: const Color(0xFF888888),
                ),
              ),
              SizedBox(height: 40 * scale),
              SizedBox(
                width: double.infinity,
                height: 110 * scale,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF3B82F6),
                    borderRadius: BorderRadius.circular(25 * scale),
                    border: Border.all(
                      color: const Color(0xFF000000),
                      width: 2 * scale,
                    ),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => Navigator.pop(ctx),
                      borderRadius: BorderRadius.circular(25 * scale),
                      child: Center(
                        child: Text(
                          '확인',
                          style: TextStyle(
                            fontSize: 48 * scale,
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
        ),
      ),
    );
  }

  /// 바스켓 확인 팝업 (초벌 팝업과 동일 스타일)
  void _showBasketConfirmDialog({
    required double scale,
    required String title,
    required String message,
    String? subMessage,
    required String confirmText,
    required Color confirmColor,
    required VoidCallback onConfirm,
  }) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        alignment: Alignment.center,
        child: Container(
          width: 1000 * scale,
          padding: EdgeInsets.all(60 * scale),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(30 * scale),
            border: Border.all(
              color: const Color(0xFF000000),
              width: 3 * scale,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF000000).withValues(alpha: 0.25),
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
                title,
                style: TextStyle(
                  fontSize: 72 * scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * scale,
                ),
              ),
              SizedBox(height: 30 * scale),
              // 구분선
              Container(
                height: 2 * scale,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * scale),
              ),
              // 메시지
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 53 * scale,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF333333),
                ),
              ),
              if (subMessage != null) ...[
                SizedBox(height: 10 * scale),
                Text(
                  subMessage,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 36 * scale,
                    color: const Color(0xFF999999),
                  ),
                ),
              ],
              SizedBox(height: 40 * scale),
              // 버튼 영역 (취소 + 확인)
              Row(
                children: [
                  // 취소 버튼
                  Expanded(
                    child: Container(
                      height: 110 * scale,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0E0E0),
                        borderRadius: BorderRadius.circular(25 * scale),
                        border: Border.all(
                          color: const Color(0xFF000000),
                          width: 2 * scale,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.pop(ctx),
                          borderRadius: BorderRadius.circular(25 * scale),
                          child: Center(
                            child: Text(
                              '취소',
                              style: TextStyle(
                                fontSize: 48 * scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF333333),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 20 * scale),
                  // 확인 버튼
                  Expanded(
                    child: Container(
                      height: 110 * scale,
                      decoration: BoxDecoration(
                        color: confirmColor,
                        borderRadius: BorderRadius.circular(25 * scale),
                        border: Border.all(
                          color: const Color(0xFF000000),
                          width: 2 * scale,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            Navigator.pop(ctx);
                            onConfirm();
                          },
                          borderRadius: BorderRadius.circular(25 * scale),
                          child: Center(
                            child: Text(
                              confirmText,
                              style: TextStyle(
                                fontSize: 48 * scale,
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
      ),
    );
  }

  void _showMoveConfirmationDialog(
    BuildContext context,
    double scale, {
    bool isDelayedPopup = false,
  }) {
    if (_manualFryerState.selectedMenu == null) return;

    // 이동할 바스켓 번호 결정 (사용불가 바스켓 제외)
    int targetBasketNumber = 1;
    if (!_basketStates[0].isEmpty) {
      // 1번 바스켓이 차있으면 2~6번 바스켓 중 비어있는 것 중 가장 큰 번호 찾기
      for (int i = _basketStates.length - 1; i >= 1; i--) {
        if (_basketStates[i].isEmpty && !_basketStates[i].isUnavailable) {
          targetBasketNumber = i + 1;
          break;
        }
      }
    }

    setState(() {
      _isDialogOpen = true; // 팝업 열림 상태로 설정
    });

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x80000000), // 반투명 검은색 배경
      builder: (context) => MoveConfirmationDialog(
        scale: scale,
        menuName: _manualFryerState.selectedMenu!.name,
        targetBasketNumber: targetBasketNumber,
        isDelayedPopup: isDelayedPopup,
        autoConfirm: _isMacroRunning,
      ),
    ).then((confirmed) {
      setState(() {
        _isDialogOpen = false; // 팝업 닫힘 상태로 설정
      });
      if (confirmed == true) {
        // 확인 버튼을 눌렀을 때 적절한 바스켓으로 이동
        _moveToAvailableBasket();
      }
    });
  }

  Future<void> _moveToAvailableBasket() async {
    if (_manualFryerState.selectedMenu == null) {
      debugPrint('⚠️  _moveToAvailableBasket: 수동 조리 튀김기에 메뉴가 없음');
      return;
    }

    final selectedMenu = _manualFryerState.selectedMenu!;
    final isTestMenu = selectedMenu.name == '테스트 메뉴';

    int targetBasketIndex = -1;
    int sourceBasketIndex = 0; // 1번 바스켓에서 출발

    // 1번 바스켓 상태 확인
    final isBasket1Empty = _basketStates[0].isEmpty;
    debugPrint('🔍 바스켓 이동 로직 시작:');
    debugPrint('  - 선택된 메뉴: ${selectedMenu.name}');
    debugPrint('  - 테스트 메뉴: $isTestMenu');
    debugPrint('  - 1번 바스켓 비어있음: $isBasket1Empty');

    // 1번 바스켓이 비어있으면 1번으로 이동
    if (isBasket1Empty) {
      targetBasketIndex = 0;
      debugPrint('  - 목적지: 1번 바스켓 (비어있음)');
    } else {
      // 1번 바스켓이 차있으면 2~6번 바스켓 중 비어있는 것 중 가장 큰 번호 찾기
      debugPrint('  - 1번 바스켓이 차있음, 다른 바스켓 찾는 중...');
      for (int i = _basketStates.length - 1; i >= 1; i--) {
        if (_basketStates[i].isEmpty) {
          targetBasketIndex = i;
          debugPrint('  - 찾은 목적지: ${i + 1}번 바스켓 (비어있음)');
          break;
        }
      }
      if (targetBasketIndex == -1) {
        debugPrint('  - ⚠️  이동할 바스켓을 찾을 수 없음 (모든 바스켓이 차있음)');
      }
    }

    // 이동할 바스켓이 없으면 리턴
    if (targetBasketIndex == -1) {
      debugPrint('❌ 이동할 바스켓이 없어 함수 종료');
      return;
    }

    final targetBasketNumber = targetBasketIndex + 1;
    final isBasket1Full = !isBasket1Empty;

    debugPrint(
      '  - 최종 목적지: $targetBasketNumber번 바스켓 (인덱스: $targetBasketIndex)',
    );
    debugPrint('  - 1번 바스켓 차있음: $isBasket1Full');

    setState(() {
      if (targetBasketIndex == 0) {
        // 1번 바스켓으로 바로 이동 (기존 로직)
        debugPrint('  - 1번 바스켓으로 바로 이동');

        // 수동 조리 튀김기의 오버쿡 상태 저장 (setState 전에 저장)
        final manualFryerIsOvercooking = _manualFryerState.isOvercooking;
        final manualFryerOvercookTime = _manualFryerState.overcookTime;
        final manualFryerCookRemainingTime =
            _manualFryerState.cookRemainingTime;

        // 1번 바스켓에 새 메뉴가 들어올 때 이전 사이클의 OUTPUT/E_OUTPUT 잔여 정리
        // (오버쿡 상태에서도 정리해야 새 OUTPUT_0 추가 시 중복 체크에 안 걸림)
        _tcpService.removeOutputCommand(0); // OUTPUT_0, E_OUTPUT_0

        _basketStates[0] = BasketState(
          basketNumber: 1,
          selectedMenu: selectedMenu,
          isPreFrying: false, // 초벌 완료
          isCooking: manualFryerCookRemainingTime > 0, // 남은 시간 있으면 조리 중
          preFryRemainingTime: 0,
          cookRemainingTime: manualFryerCookRemainingTime,
          isOvercooking: manualFryerIsOvercooking,
          overcookTime: manualFryerOvercookTime,
        );

        // 수동 조리 튀김기 초기화
        _manualFryerState = FryerState();

        if (manualFryerIsOvercooking) {
          debugPrint('  → 오버쿡 상태 전달: +${manualFryerOvercookTime}초');
        }

        // 1번 바스켓이 채워진 후 처리
        WidgetsBinding.instance.addPostFrameCallback((_) {
          debugPrint(
            '[DEBUG] 수동→바스켓1 postFrameCallback: isRunning=${_tcpService.isRunning}, isOvercooking=$manualFryerIsOvercooking, cookRemaining=$manualFryerCookRemainingTime',
          );
          debugPrint(
            '[DEBUG]   큐: ${_tcpService.queueCommands}, 6601연결: ${_tcpService.isServerConnected}',
          );
          if (manualFryerIsOvercooking || manualFryerCookRemainingTime <= 0) {
            // 오버쿡 또는 조리 완료 상태로 도착 → OUTPUT 추가
            _tcpService.removeOutputCommand(0);
            _tcpService.removeShakeCommand(0);
            _tcpService.removeShapingCommand(0);
            _tcpService.removeAllMoveCommands();

            final isProductionMode = ConfigService.isProductionMode();
            if (isProductionMode) {
              debugPrint(
                '[DEBUG]   → 생산량/AI 모드: _checkAndAddEmergencyOutputForBasket0 호출',
              );
              _checkAndAddEmergencyOutputForBasket0(_basketStates[0]);
            } else {
              _tcpService.sendMessage('OUTPUT_0');
              debugPrint('🍗 초벌 완료/오버쿡 상태로 1번 바스켓 도착 → OUTPUT_0 추가 (조리 준수 모드)');
            }
          } else {
            // 정상 상태면 MOVE 명령어 자동 체크
            _checkAndAddMoveCommand();
          }
        });
      } else {
        // 다른 바스켓으로 이동 예정
        debugPrint('  - $targetBasketNumber번 바스켓으로 이동 예정');

        // 1번 바스켓이 오버쿡 상태면 이동 예약을 만들면 안 됨
        if (_basketStates[0].isOvercooking) {
          debugPrint('  ⚠️  1번 바스켓 오버쿡 상태: 이동 예정 예약(pendingMoveTo) 생성 안 함');
          // 예약/대기 상태 해제 + MOVE 명령 제거
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }
          _tcpService.removeAllMoveCommands();
          return;
        }

        // 모든 바스켓의 예약 상태 초기화 (2~6번 바스켓)
        for (int i = 1; i < _basketStates.length; i++) {
          _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
        }

        // 목적지 바스켓만 대기중 상태로 설정
        _basketStates[targetBasketIndex] = _basketStates[targetBasketIndex]
            .copyWith(isWaiting: true);

        // 1번 바스켓에 이동 예정 상태 설정 (INPUT_END를 받으면 1번 바스켓에 메뉴가 들어감)
        // 수동 조리 튀김기의 메뉴 정보를 임시로 저장해두기 위해 pendingMoveTo에 목적지 저장
        _basketStates[sourceBasketIndex] = _basketStates[sourceBasketIndex]
            .copyWith(pendingMoveTo: targetBasketNumber);

        // 수동 조리 튀김기는 아직 초기화하지 않음 (INPUT_END 후 1번 바스켓 채우고 초기화)
      }
    });

    // 테스트 메뉴인 경우 INPUT_0 명령어 전송
    if (isTestMenu) {
      debugPrint('  - 테스트 메뉴: INPUT_0 명령어 전송');
      _tcpService.sendMessage('INPUT_0');
    } else {
      // setState() 후 실제 바스켓 상태 다시 확인
      final actualBasket1Full = !_basketStates[0].isEmpty;

      // 다른 바스켓(2~6번) 중 하나라도 비어있는지 확인 (큰 번호부터 찾기)
      bool hasEmptyOtherBasket = false;
      int emptyBasketIndex = -1;
      for (int i = _basketStates.length - 1; i >= 1; i--) {
        if (_basketStates[i].isEmpty) {
          hasEmptyOtherBasket = true;
          emptyBasketIndex = i; // 가장 큰 번호의 비어있는 바스켓
          break;
        }
      }

      debugPrint('  - 일반 메뉴: 명령어 전송 조건 확인 (setState 후)');
      debugPrint('    - 실제 1번 바스켓 차있음: $actualBasket1Full');
      debugPrint('    - 다른 바스켓(2~6번) 중 비어있는 바스켓 있음: $hasEmptyOtherBasket');
      debugPrint('    - targetBasketIndex: $targetBasketIndex');
      if (hasEmptyOtherBasket) {
        debugPrint(
          '    - 비어있는 바스켓 인덱스: $emptyBasketIndex (${emptyBasketIndex + 1}번)',
        );
      }

      // 1번 바스켓이 비어있으면 바로 이동 (INPUT_END 없이)
      if (!actualBasket1Full && targetBasketIndex == 0) {
        debugPrint('✅ 1번 바스켓이 비어있어 바로 이동 완료');
        // 1번 바스켓이 채워진 후 MOVE 명령어 자동 체크
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _checkAndAddMoveCommand();
        });
      } else if (actualBasket1Full && hasEmptyOtherBasket) {
        // 1번 바스켓이 차있고 다른 바스켓으로 이동 예정인 경우
        // MOVE 명령어는 _checkAndAddMoveCommand()에서 처리하므로 여기서는 추가하지 않음
        debugPrint('  - 1번 바스켓이 차있어 다른 바스켓으로 이동 예정');
        debugPrint('  - MOVE 명령어는 _checkAndAddMoveCommand()에서 자동으로 추가됨');
        // INPUT_END를 받으면 _handleInputEnd()에서 _checkAndAddMoveCommand() 호출됨
      } else {
        debugPrint('⚠️  MOVE 명령어 전송 조건 불만족:');
        debugPrint('    - 실제 1번 바스켓 차있음: $actualBasket1Full');
        debugPrint('    - 다른 바스켓 비어있음: $hasEmptyOtherBasket');
        debugPrint('    - targetBasketIndex: $targetBasketIndex');
      }
    }
  }

  // 1번 바스켓이 차있고 다른 바스켓이 비어있으면 MOVE 명령어 자동 추가 (통합된 유일한 전송 지점)
  Future<void> _checkAndAddMoveCommand() async {
    // 이미 체크 중이면 리턴 (중복 방지)
    if (_isCheckingMoveCommand) {
      debugPrint('⚠️  MOVE 명령어 체크 중복 방지: 이미 체크 중입니다.');
      return;
    }

    _isCheckingMoveCommand = true;

    try {
      // 충돌/비상정지 복구 대기 중에는 새 MOVE 생성하지 않음
      if (_isEmergencyStopped) {
        debugPrint('🔍 MOVE 명령어 체크: 비상정지 복구 대기 중 - 새 MOVE 생성 안 함');
        return;
      }
      // (복구 완료 시 reexecutePendingCommand에서 원래 명령어를 재수행함)
      if (_tcpService.lastWorkCommandBeforeCollision != null) {
        debugPrint('🔍 MOVE 명령어 체크: 충돌/비상정지 복구 대기 중 - 새 MOVE 생성 안 함');
        return;
      }

      // 1번 바스켓에 메뉴가 있는지 확인
      final isBasket1Full = !_basketStates[0].isEmpty;

      if (!isBasket1Full) {
        debugPrint('🔍 MOVE 명령어 체크: 1번 바스켓이 비어있음 - MOVE 명령어 불필요');
        return;
      }

      // 한번 예약되면 예약된 바스켓은 변하지 않음
      final basket1 = _basketStates[0];
      if (basket1.pendingMoveTo != null) {
        debugPrint(
          '🔍 MOVE 명령어 체크: 이미 예약됨 (${basket1.pendingMoveTo}번 바스켓) - 예약 변경 안 함',
        );
        return;
      }

      // 1번 바스켓이 오버쿡(또는 오버쿡 한계 도달) 상태면 MOVE 예약/명령 생성 금지
      // - 이 경우 "X번으로 이동 예정" UI가 떠도 안 되고, 예약 상태도 잡히면 안 됨
      bool isOvercookBlocked = false;
      if (basket1.selectedMenu != null) {
        final totalCookTime = basket1.selectedMenu!.cookTime;
        final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
        final overcookLimit = ((totalCookTime * overcookPercent / 100).round())
            .clamp(1, totalCookTime);
        isOvercookBlocked =
            basket1.isOvercooking || basket1.overcookTime >= overcookLimit;
      }

      if (isOvercookBlocked) {
        debugPrint('🔒 MOVE 예약 차단: 1번 바스켓 오버쿡 상태/한계 도달로 이동 예약 불가');
        // 기존 MOVE 예약/상태가 있으면 모두 해제
        final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
        if (currentPendingMoveTo != null) {
          setState(() {
            _basketStates[0] = _basketStates[0].copyWith(
              clearPendingMoveTo: true,
              isWaiting: false,
              isArrivingSoon: false,
            );
            if (currentPendingMoveTo >= 2 && currentPendingMoveTo <= 6) {
              final targetBasketIndex = currentPendingMoveTo - 1;
              _basketStates[targetBasketIndex] =
                  _basketStates[targetBasketIndex].copyWith(
                    isWaiting: false,
                    isArrivingSoon: false,
                  );
            }
            for (int j = 1; j < _basketStates.length; j++) {
              _basketStates[j] = _basketStates[j].copyWith(
                isWaiting: false,
                isArrivingSoon: false,
              );
            }
          });
        }
        _tcpService.removeAllMoveCommands();
        return;
      }

      // 생산량/AI 모드: 95% 이상이면 MOVE 불필요 (조리 완료 시 자동 OUTPUT 또는 E_OUTPUT)
      if (!ConfigService.isRecipeMode() && basket1.selectedMenu != null) {
        final totalCookTime = basket1.selectedMenu!.cookTime;
        final progressPercent = totalCookTime > 0
            ? ((totalCookTime - basket1.cookRemainingTime) /
                  totalCookTime *
                  100)
            : 100.0;
        if (progressPercent >= 95) {
          debugPrint(
            '🔒 MOVE 스킵: 조리 ${progressPercent.toStringAsFixed(0)}% (생산량/AI 모드 95% 이상 → MOVE 불필요)',
          );
          return;
        }
      }

      // 2~6번 바스켓 중 하나라도 비어있는지 확인 (큰 번호부터 찾기)
      // 사용불가 바스켓은 제외
      bool hasEmptyOtherBasket = false;
      int emptyBasketIndex = -1;
      for (int i = _basketStates.length - 1; i >= 1; i--) {
        if (_basketStates[i].isEmpty && !_basketStates[i].isUnavailable) {
          hasEmptyOtherBasket = true;
          emptyBasketIndex = i; // 가장 큰 번호의 비어있는 바스켓
          break;
        }
      }

      debugPrint('🔍 MOVE 명령어 자동 체크 (통합 전송 지점):');
      debugPrint('  - 1번 바스켓 차있음: $isBasket1Full');
      debugPrint('  - 다른 바스켓(2~6번) 중 비어있는 바스켓 있음: $hasEmptyOtherBasket');

      // E_OUTPUT_0가 큐에 있으면 MOVE 명령어 추가하지 않음
      final queueCommands = _tcpService.queueCommands;
      final hasEmergencyOutput0 = queueCommands.contains('E_OUTPUT_0');

      if (hasEmergencyOutput0) {
        debugPrint('🔍 MOVE 명령어 체크: E_OUTPUT_0가 큐에 있음 - MOVE 명령어 추가 안 함');
        // 1번 바스켓의 이동 예정 상태 제거
        final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
        if (currentPendingMoveTo != null) {
          setState(() {
            _basketStates[0] = _basketStates[0].copyWith(
              clearPendingMoveTo: true,
              isWaiting: false,
              isArrivingSoon: false,
            );
            // 목적지 바스켓의 예약 상태 해제
            if (currentPendingMoveTo >= 2 && currentPendingMoveTo <= 6) {
              final targetBasketIndex = currentPendingMoveTo - 1;
              _basketStates[targetBasketIndex] =
                  _basketStates[targetBasketIndex].copyWith(
                    isWaiting: false,
                    isArrivingSoon: false,
                  );
            }
            // 모든 바스켓의 예약 상태 초기화
            for (int j = 1; j < _basketStates.length; j++) {
              _basketStates[j] = _basketStates[j].copyWith(
                isWaiting: false,
                isArrivingSoon: false,
              );
            }
          });
          debugPrint('  - 1번 바스켓 "$currentPendingMoveTo번으로 이동 예정" 상태 메시지 제거');
        }
        return;
      }

      // E_OUTPUT_0가 큐에 있으면 MOVE 명령어 추가하지 않음 (이미 위에서 체크했지만 재확인)
      if (hasEmergencyOutput0) {
        debugPrint('  ⚠️  MOVE 명령어 추가 조건 불만족: E_OUTPUT_0가 큐에 있음');
        return;
      }

      // 1번 바스켓이 차있고 비어있는 바스켓이 있으면 MOVE 명령어 추가
      if (isBasket1Full && hasEmptyOtherBasket) {
        // pendingMoveTo 재확인 (async 갭 사이에 다른 호출이 설정했을 수 있음)
        if (_basketStates[0].pendingMoveTo != null) {
          debugPrint(
            '🔍 MOVE 명령어 체크: 이미 예약됨 (${_basketStates[0].pendingMoveTo}번 바스켓) - 예약 변경 안 함 (재확인)',
          );
          return;
        }

        final targetBasketNumber = emptyBasketIndex + 1;
        final moveCommand = 'MOVE_${targetBasketNumber - 1}';

        // 큐에 이미 MOVE 명령어가 있는지 확인 (어떤 MOVE든 1개만 허용)
        final existingMove = queueCommands
            .where((cmd) => cmd.toUpperCase().startsWith('MOVE_'))
            .toList();
        if (existingMove.isNotEmpty) {
          debugPrint('⚠️  MOVE 명령어 중복 방지: 큐에 이미 MOVE 있음 ($existingMove)');
          debugPrint('  - 큐 내용: $queueCommands');
          return;
        }

        debugPrint('═══════════════════════════════════════════════════════');
        debugPrint('🚀 MOVE 명령어 자동 추가 (통합 전송 지점):');
        debugPrint('  - 1번 바스켓 차있음: $isBasket1Full');
        debugPrint('  - 다른 바스켓 비어있음: $hasEmptyOtherBasket');
        debugPrint('  - 목적지 바스켓 번호: $targetBasketNumber');
        debugPrint('  - 전송할 명령어: $moveCommand');
        debugPrint('  - RUNNING 상태: ${_tcpService.isRunning}');
        debugPrint('  - 큐 내용: $queueCommands');
        debugPrint('═══════════════════════════════════════════════════════');

        // pendingMoveTo를 먼저 설정하여 다른 호출이 끼어들지 못하게 잠금
        setState(() {
          // 모든 바스켓의 예약 상태 초기화 (2~6번 바스켓)
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }

          // 1번 바스켓에 이동 예정 정보 설정
          _basketStates[0] = _basketStates[0].copyWith(
            pendingMoveTo: targetBasketNumber,
          );
          // 목적지 바스켓만 예약 상태로 설정
          _basketStates[emptyBasketIndex] = _basketStates[emptyBasketIndex]
              .copyWith(isWaiting: true);
        });

        // sendMessage()에서도 중복 체크를 하므로, 여기서는 로그만 남김
        final result = await _tcpService.sendMessage(moveCommand);
        if (result) {
          debugPrint('  ✅ MOVE 명령어 큐 추가 성공');
          debugPrint('  ✅ 이동 예정 상태 표시: 1번 바스켓 → $targetBasketNumber번 바스켓');
        } else {
          debugPrint('  ❌ MOVE 명령어 큐 추가 실패 (중복 또는 기타 이유)');
        }
      } else {
        debugPrint('  ⚠️  MOVE 명령어 추가 조건 불만족');
        debugPrint('    - 1번 바스켓 차있음: $isBasket1Full');
        debugPrint('    - 다른 바스켓 비어있음: $hasEmptyOtherBasket');
      }
    } finally {
      _isCheckingMoveCommand = false;
    }
  }

  // 오버쿡 상태일 때 긴급 출력 명령어 추가 (1번 바스켓용, 생산량/AI 모드 전용)
  void _checkAndAddEmergencyOutputForBasket0(BasketState basket) {
    if (basket.selectedMenu == null || !basket.isOvercooking) {
      return;
    }

    // 레시피 준수 모드에서는 E_OUTPUT 생성 안 함
    if (!ConfigService.isProductionMode()) {
      return;
    }

    final totalCookTime = basket.selectedMenu!.cookTime;
    final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
    final overcookLimit = ((totalCookTime * overcookPercent / 100).round())
        .clamp(1, totalCookTime);
    final isProductionMode = true; // 위에서 이미 체크됨

    // 오버쿡 상태일 때 긴급 출력 명령어 추가
    // (초벌에서 이미 오버쿡 상태면 1번 바스켓 이동 시 즉시 이머전시 명령어 추가)
    if (basket.isOvercooking) {
      // 비상정지 중에는 E_OUTPUT 추가하지 않음 (복구 후 타이머 틱에서 재추가됨)
      if (_isEmergencyStopped) {
        return;
      }

      // 이미 꺼내기 중이면 이머전시 명령어를 추가하지 않음
      // basket.isOutputting은 MOTION_START에서 설정되므로,
      // OUTPUT_START를 받았을 때는 _tcpService.isBasketOutputting()으로 확인
      if (basket.isOutputting || _tcpService.isBasketOutputting(0)) {
        return;
      }

      // 생산량/AI 모드: 성형 미완료 시 E_SHAPING_OUTPUT, 완료 시 E_OUTPUT
      // 레시피 모드: 항상 E_OUTPUT (SHAPING_OUTPUT 없음)
      final needsShaping = basket.selectedMenu!.shapeStartRemainingTime > 0;
      final hasShapingCompleted = basket.hasShapingCompleted;
      final emergencyCommand =
          (isProductionMode && needsShaping && !hasShapingCompleted)
          ? 'E_SHAPING_OUTPUT_0'
          : 'E_OUTPUT_0';

      // 큐에 이미 같은 명령어가 있는지 확인
      final queueCommands = _tcpService.queueCommands;
      final alreadyInQueue = queueCommands.contains(emergencyCommand);

      if (!alreadyInQueue) {
        // 기존 OUTPUT 명령어 제거
        _tcpService.removeOutputCommand(0);
        // E_OUTPUT 추가 시 해당 바스켓의 SHAKE, SHAPING 명령어 제거
        _tcpService.removeShakeCommand(0);
        _tcpService.removeShapingCommand(0);

        debugPrint('═══════════════════════════════════════════════════════');
        debugPrint('🚨 수동 조리 튀김기 → 1번 바스켓: 오버쿡 상태 감지, 이머전시 명령어 추가');
        debugPrint('  - 바스켓 번호: 1');
        debugPrint('  - 메뉴: ${basket.selectedMenu?.name}');
        debugPrint('  - 총 조리시간: $totalCookTime초');
        debugPrint('  - 오버쿡 퍼센트: $overcookPercent%');
        debugPrint('  - 오버쿡 한계: $overcookLimit초');
        debugPrint('  - 현재 오버쿡 시간: ${basket.overcookTime}초');
        debugPrint('  - 운영 모드: AI 모드');
        debugPrint('  - 선택된 명령어: $emergencyCommand');
        if (_isEmergencyStopped) debugPrint('  - 비상정지 중: 큐에 쌓이지만 전송 대기');
        debugPrint('═══════════════════════════════════════════════════════');

        // 1번 바스켓의 이동 예정 상태 제거
        final currentPendingMoveTo = _basketStates[0].pendingMoveTo;
        if (currentPendingMoveTo != null) {
          setState(() {
            _basketStates[0] = _basketStates[0].copyWith(
              clearPendingMoveTo: true,
              isWaiting: false,
              isArrivingSoon: false,
            );

            // MOVE 명령어 제거
            _tcpService.removeAllMoveCommands();

            // 목적지 바스켓의 예약 상태 해제
            if (currentPendingMoveTo >= 2 && currentPendingMoveTo <= 6) {
              final targetBasketIndex = currentPendingMoveTo - 1;
              _basketStates[targetBasketIndex] =
                  _basketStates[targetBasketIndex].copyWith(
                    isWaiting: false,
                    isArrivingSoon: false,
                  );
            }

            // 모든 바스켓의 예약 상태 초기화
            for (int j = 1; j < _basketStates.length; j++) {
              _basketStates[j] = _basketStates[j].copyWith(
                isWaiting: false,
                isArrivingSoon: false,
              );
            }
          });
          debugPrint(
            '  - 1번 바스켓 이머전시 명령어 추가: "$currentPendingMoveTo번으로 이동 예정" 상태 메시지 즉시 제거',
          );
        }

        _tcpService.sendEmergencyMessage(emergencyCommand).then((result) {
          if (result) {
            debugPrint('  ✅ 이머전시 명령어 큐 맨 앞에 추가 성공');
          } else {
            debugPrint('  ❌ 이머전시 명령어 큐 추가 실패');
          }
        });
      } else {
        debugPrint('  ℹ️  이미 큐에 이머전시 명령어가 있어 추가 안 함');
      }
    }
  }

  // INPUT_END 메시지 수신 시 처리: 1번 바스켓 채우기
  void _handleInputEnd() {
    if (_manualFryerState.selectedMenu == null) {
      debugPrint('⚠️  INPUT_END 수신했지만 수동 조리 튀김기에 메뉴가 없음');
      // 수동 조리 튀김기에 메뉴가 없어도 1번 바스켓 상태를 체크
      _checkAndAddMoveCommand();
      return;
    }

    final selectedMenu = _manualFryerState.selectedMenu!;

    // E_OUTPUT_0가 큐에 있으면 pendingMoveTo를 null로 설정
    final queueCommands = _tcpService.queueCommands;
    final hasEmergencyOutput0 = queueCommands.contains('E_OUTPUT_0');

    // E_OUTPUT_0가 큐에 있으면 pendingMoveTo를 null로 설정
    final pendingMoveTo = hasEmergencyOutput0
        ? null
        : _basketStates[0].pendingMoveTo;

    // 수동 조리 튀김기의 오버쿡 상태 저장 (setState 전에 저장)
    final manualFryerIsOvercooking = _manualFryerState.isOvercooking;
    final manualFryerOvercookTime = _manualFryerState.overcookTime;
    final manualFryerCookRemainingTime = _manualFryerState.cookRemainingTime;

    setState(() {
      // 1번 바스켓에 메뉴 채우기 (INPUT_END를 받았으므로 메뉴가 들어옴)
      _basketStates[0] = BasketState(
        basketNumber: 1,
        selectedMenu: selectedMenu,
        isPreFrying: false, // 초벌 완료
        isCooking: !manualFryerIsOvercooking, // 오버쿡 중이면 조리 중 아님
        preFryRemainingTime: 0,
        cookRemainingTime: manualFryerCookRemainingTime,
        pendingMoveTo: pendingMoveTo, // E_OUTPUT_0가 있으면 null
        // 수동 조리 튀김기의 오버쿡 상태 유지
        isOvercooking: manualFryerIsOvercooking,
        overcookTime: manualFryerOvercookTime,
        hasShapingCompleted: false, // 새 메뉴가 들어오므로 성형 완료 플래그 리셋
      );

      // 수동 조리 튀김기 초기화
      _manualFryerState = FryerState();

      debugPrint('✅ INPUT_END 처리 완료: 1번 바스켓에 ${selectedMenu.name} 채움');
      if (manualFryerIsOvercooking) {
        debugPrint('  → 오버쿡 상태 유지: +${manualFryerOvercookTime}초');
      }
      if (pendingMoveTo != null) {
        debugPrint('  → $pendingMoveTo번 바스켓으로 이동 예정');
      } else if (hasEmergencyOutput0) {
        debugPrint('  → E_OUTPUT_0가 큐에 있어 이동 예정 상태 제거');
      }
    });

    // UI상에서 1번 바스켓에 메뉴가 들어가면 바로 MOVE 체크 (INPUT_END 대기하지 않음)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 레시피 모드에서 오버쿡이거나 조리시간이 0이면 바로 OUTPUT_0 추가
      final isRecipeMode = ConfigService.isRecipeMode();
      final isCookingComplete = manualFryerCookRemainingTime <= 0;

      // 조리 진행률 계산 (생산량/AI 모드: 95% 이상이면 MOVE 불필요)
      final totalCookTimeForProgress = selectedMenu.cookTime;
      final cookingProgressPercent = totalCookTimeForProgress > 0
          ? ((totalCookTimeForProgress - manualFryerCookRemainingTime) /
                totalCookTimeForProgress *
                100)
          : 100.0;
      final isNearComplete = cookingProgressPercent >= 95;

      if (isRecipeMode && (manualFryerIsOvercooking || isCookingComplete)) {
        _tcpService.removeAllMoveCommands();
        // MOVE 관련 상태 초기화
        setState(() {
          // 모든 바스켓의 예약 상태 초기화
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }
          // 1번 바스켓의 이동 예정 정보 제거
          _basketStates[0] = _basketStates[0].copyWith(
            clearPendingMoveTo: true,
          );
        });

        if (manualFryerIsOvercooking) {
          debugPrint('  ⚠️  레시피 모드 + 오버쿡 상태: MOVE 제거 및 OUTPUT_0 추가');
        } else {
          debugPrint('  ⚠️  레시피 모드 + 조리완료 상태: MOVE 제거 및 OUTPUT_0 추가');
        }

        // 레시피 모드에서는 일반 OUTPUT_0 추가 (E_OUTPUT이 아닌)
        final queueCommands = _tcpService.queueCommands;
        final alreadyHasOutput0 =
            queueCommands.contains('OUTPUT_0') ||
            queueCommands.contains('E_OUTPUT_0') ||
            queueCommands.contains('E_OUTPUT_0');

        if (!alreadyHasOutput0) {
          _tcpService.sendMessage('OUTPUT_0');
          debugPrint('  ✅ OUTPUT_0 명령어 큐에 추가');
        } else {
          debugPrint('  ⚠️  이미 OUTPUT_0 관련 명령어가 큐에 있음');
        }
      } else if (manualFryerIsOvercooking) {
        // 오버쿡 상태: MOVE 제거 후 모드에 따라 OUTPUT 추가
        _tcpService.removeAllMoveCommands();
        // MOVE 관련 상태 초기화
        setState(() {
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }
          _basketStates[0] = _basketStates[0].copyWith(
            clearPendingMoveTo: true,
          );
        });
        debugPrint('  ⚠️  오버쿡 상태: 기존 MOVE 제거 및 새 MOVE 추가 안 함');

        if (ConfigService.isProductionMode()) {
          // 생산량/AI 모드: E_OUTPUT_0 (긴급 출력)
          _checkAndAddEmergencyOutputForBasket0(_basketStates[0]);
        } else {
          // 조리 준수 모드: OUTPUT_0 (일반 출력)
          _tcpService.removeOutputCommand(0);
          _tcpService.sendMessage('OUTPUT_0');
          debugPrint('  ✅ 오버쿡 + 조리준수 모드: OUTPUT_0 추가');
        }
      } else if (!isRecipeMode && isNearComplete) {
        // 생산량/AI 모드: 95% 이상이면 MOVE 불필요 (조리 완료 시 자동 OUTPUT 또는 E_OUTPUT)
        _tcpService.removeAllMoveCommands();
        setState(() {
          for (int i = 1; i < _basketStates.length; i++) {
            _basketStates[i] = _basketStates[i].copyWith(isWaiting: false);
          }
          _basketStates[0] = _basketStates[0].copyWith(
            clearPendingMoveTo: true,
          );
        });
        debugPrint(
          '  ℹ️  생산량/AI 모드 + 조리 ${cookingProgressPercent.toStringAsFixed(0)}%: MOVE 없이 대기 (잔여 ${manualFryerCookRemainingTime}초)',
        );
      } else if (!hasEmergencyOutput0) {
        // 정상 상태로 새 메뉴가 들어왔으면, 이전 사이클의 E_OUTPUT_0 잔여 제거
        // (잔여가 남아있으면 MOVE 예약이 영구 차단될 수 있음)
        _tcpService.removeOutputCommand(0); // OUTPUT_0, E_OUTPUT_0

        // 정상 상태이고 E_OUTPUT_0가 없으면 MOVE 명령어 자동 체크
        _checkAndAddMoveCommand();
      } else {
        debugPrint('  ⚠️  E_OUTPUT_0가 큐에 있어 MOVE 명령어 추가 안 함');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;

    // 가로 모드 강제: 세로가 더 길면 가로/세로를 교체 (main.dart와 동일한 로직)
    final isPortrait = screenHeight > screenWidth;
    final effectiveWidth = isPortrait ? screenHeight : screenWidth;
    final effectiveHeight = isPortrait ? screenWidth : screenHeight;

    // 타겟 해상도 비율에 맞춰 스케일 계산 (main.dart와 동일한 로직)
    final widthScale = effectiveWidth / targetWidth;
    final heightScale = effectiveHeight / targetHeight;
    final scale = widthScale < heightScale ? widthScale : heightScale;

    // 팝업 표시 (초벌 완료 + 1번 바스켓 비어있음) - 한 번만
    if (_shouldShowMoveDialog && !_hasShownMoveDialog) {
      final isDelayed = _isDelayedPopup;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _shouldShowMoveDialog = false;
        _hasShownMoveDialog = true; // 팝업 표시 플래그 설정
        _isDelayedPopup = false;

        _showMoveConfirmationDialog(context, scale, isDelayedPopup: isDelayed);
      });
    }

    return Scaffold(
      backgroundColor: const Color(0xFFFFFFFF),
      body: Column(
        children: [
          // 상단 현황판
          StatusPanel(
            scale: scale,
            onMenuSelected: _onMenuSelected,
            manualFryerState: _manualFryerState,
            isBasket1Empty: _basketStates[0].isEmpty,
            isPreFryPopupDelayed: _preFryPopupDelay > 0,
            isPreFryDelayDone: _preFryDelayDone,
            commandQueue: _tcpService.queueCommands,
            onCancelPreFryer: _cancelPreFryerMenu,
            basketStates: _basketStates,
            completeTrayStates: _completeTrayStates,
            onClearTray: (trayIndex) {
              debugPrint('🧹 완료 트레이 ${trayIndex + 1}번 수동 초기화');
              // 6601로 MANUAL_OUT_X_OFF 전송
              _tcpService.sendManualTrayOff(trayIndex);
              setState(() {
                _completeTrayStates[trayIndex] = CompleteTrayState(
                  trayNumber: trayIndex + 1,
                );
              });
            },
          ),

          // 메인 콘텐츠 영역 (스크롤 없음, 하단 네비게이션 바 고려)
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                top: 2 * scale,
                bottom: 2 * scale, // 하단 네비게이션 바와의 간격
              ),
              child: SlotGrid(
                scale: scale,
                basketStates: _basketStates,
                isPreFryComplete:
                    !_manualFryerState.isEmpty &&
                    !_manualFryerState.isPreFrying &&
                    _manualFryerState.preFryRemainingTime == 0 &&
                    _manualFryerState.selectedMenu != null,
                isDialogOpen: _isDialogOpen, // 팝업 열림 상태 전달
                onCleanUp: _onCleanUp,
                onCleanEnd: _onCleanEnd,
                onCardTap: _onBasketCardTap,
                onOutputQueued: (basketIndex) {
                  setState(() {
                    _basketStates[basketIndex] = _basketStates[basketIndex]
                        .copyWith(isOutputQueued: true);
                  });
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
