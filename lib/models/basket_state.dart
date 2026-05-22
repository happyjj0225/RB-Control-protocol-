import '../config/menu_config.dart';

class BasketState {
  final int basketNumber;
  MenuConfig? selectedMenu;
  bool isPreFrying; // 초벌 중
  bool isCooking; // 조리 중
  bool isShaking; // 흔들기 중
  bool isShaping; // 성형 중
  int preFryRemainingTime; // 초벌 남은 시간 (초)
  int cookRemainingTime; // 조리 남은 시간 (초)
  int shakeRemainingTime; // 흔들기 남은 시간 (초)
  int shapeRemainingTime; // 성형 남은 시간 (초)
  bool isWaiting; // 대기중 상태 (목적지 바스켓)
  int? pendingMoveTo; // 몇 번 바스켓으로 이동 예정인지 (출발지 바스켓)
  bool isMoving; // 이동중 상태 (1번 바스켓)
  bool isArrivingSoon; // 곧 도착 예정 상태 (목적지 바스켓)
  bool isUnavailable; // 사용불가 상태 (수동 설정)
  bool isOutputting; // 꺼내기중 상태
  bool isInitializing; // 정리중 상태
  bool isOvercooking; // 오버쿡 중
  int overcookTime; // 오버쿡 경과 시간 (초)
  bool hasShakingCompleted; // 흔들기 완료 여부
  bool hasShapingCompleted; // 성형 완료 여부
  bool isCleaning; // 튀김기 청소 진행 중
  bool isCleaningDone; // 튀김기 청소 완료 (CLEAN_UP_END 수신)
  bool isStopped; // 비상정지/충돌로 동작 중단됨
  bool isOutputQueued; // 꺼내기 대기중 (큐에 OUTPUT 명령 있음)
  bool isCompleteHistoryRecorded; // 완료 이력 기록 여부

  BasketState({
    required this.basketNumber,
    this.selectedMenu,
    this.isPreFrying = false,
    this.isCooking = false,
    this.isShaking = false,
    this.isShaping = false,
    this.preFryRemainingTime = 0,
    this.cookRemainingTime = 0,
    this.shakeRemainingTime = 0,
    this.shapeRemainingTime = 0,
    this.isWaiting = false,
    this.pendingMoveTo,
    this.isMoving = false,
    this.isArrivingSoon = false,
    this.isUnavailable = false,
    this.isOutputting = false,
    this.isInitializing = false,
    this.isOvercooking = false,
    this.overcookTime = 0,
    this.hasShakingCompleted = false,
    this.hasShapingCompleted = false,
    this.isCleaning = false,
    this.isCleaningDone = false,
    this.isStopped = false,
    this.isOutputQueued = false,
    this.isCompleteHistoryRecorded = false,
  });

  BasketState copyWith({
    MenuConfig? selectedMenu,
    bool? isPreFrying,
    bool? isCooking,
    bool? isShaking,
    bool? isShaping,
    int? preFryRemainingTime,
    int? cookRemainingTime,
    int? shakeRemainingTime,
    int? shapeRemainingTime,
    bool? isWaiting,
    int? pendingMoveTo,
    bool clearPendingMoveTo = false, // pendingMoveTo를 null로 설정하려면 true
    bool? isMoving,
    bool? isArrivingSoon,
    bool? isUnavailable,
    bool? isOutputting,
    bool? isInitializing,
    bool? isOvercooking,
    int? overcookTime,
    bool? hasShakingCompleted,
    bool? hasShapingCompleted,
    bool? isCleaning,
    bool? isCleaningDone,
    bool? isStopped,
    bool? isOutputQueued,
    bool? isCompleteHistoryRecorded,
  }) {
    return BasketState(
      basketNumber: basketNumber,
      selectedMenu: selectedMenu ?? this.selectedMenu,
      isPreFrying: isPreFrying ?? this.isPreFrying,
      isCooking: isCooking ?? this.isCooking,
      isShaking: isShaking ?? this.isShaking,
      isShaping: isShaping ?? this.isShaping,
      preFryRemainingTime: preFryRemainingTime ?? this.preFryRemainingTime,
      cookRemainingTime: cookRemainingTime ?? this.cookRemainingTime,
      shakeRemainingTime: shakeRemainingTime ?? this.shakeRemainingTime,
      shapeRemainingTime: shapeRemainingTime ?? this.shapeRemainingTime,
      isWaiting: isWaiting ?? this.isWaiting,
      pendingMoveTo: clearPendingMoveTo
          ? null
          : (pendingMoveTo ?? this.pendingMoveTo),
      isMoving: isMoving ?? this.isMoving,
      isArrivingSoon: isArrivingSoon ?? this.isArrivingSoon,
      isUnavailable: isUnavailable ?? this.isUnavailable,
      isOutputting: isOutputting ?? this.isOutputting,
      isInitializing: isInitializing ?? this.isInitializing,
      isOvercooking: isOvercooking ?? this.isOvercooking,
      overcookTime: overcookTime ?? this.overcookTime,
      hasShakingCompleted: hasShakingCompleted ?? this.hasShakingCompleted,
      hasShapingCompleted: hasShapingCompleted ?? this.hasShapingCompleted,
      isCleaning: isCleaning ?? this.isCleaning,
      isCleaningDone: isCleaningDone ?? this.isCleaningDone,
      isStopped: isStopped ?? this.isStopped,
      isOutputQueued: isOutputQueued ?? this.isOutputQueued,
      isCompleteHistoryRecorded:
          isCompleteHistoryRecorded ?? this.isCompleteHistoryRecorded,
    );
  }

  bool get isEmpty => selectedMenu == null;
}
