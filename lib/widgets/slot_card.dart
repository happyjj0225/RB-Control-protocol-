import 'dart:async';
import 'package:flutter/material.dart';
import '../models/basket_state.dart';
import '../services/config_service.dart';

class SlotCard extends StatefulWidget {
  final int slotNumber;
  final double scale;
  final BasketState basketState;
  final bool shouldBlink; // 이동 예정일 때 깜박거림
  final bool isPreFryComplete; // 초벌 완료 상태
  final bool isDialogOpen; // 팝업이 열려있는지 여부

  const SlotCard({
    super.key,
    required this.slotNumber,
    required this.scale,
    required this.basketState,
    this.shouldBlink = false,
    this.isPreFryComplete = false,
    this.isDialogOpen = false,
  });

  @override
  State<SlotCard> createState() => _SlotCardState();
}

class _SlotCardState extends State<SlotCard>
    with SingleTickerProviderStateMixin {
  Timer? _blinkTimer;
  bool _isBlinking = false;
  late AnimationController _blinkController; // down.png와 동일한 타이밍용

  @override
  void initState() {
    super.initState();
    // down.png와 동일한 타이밍의 AnimationController 초기화
    _blinkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    // 이동 예정일 때 깜박거림 시작
    if (widget.shouldBlink) {
      _startBlinking();
    }
    // 오버쿡 중이고 한계에 도달했으면 깜박거림 시작
    if (widget.basketState.isOvercooking &&
        widget.basketState.selectedMenu != null) {
      final totalCookTime = widget.basketState.selectedMenu!.cookTime;
      final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
      final overcookLimit = ((totalCookTime * overcookPercent / 100).round())
          .clamp(1, totalCookTime);
      if (widget.basketState.overcookTime >= overcookLimit) {
        _startBlinking();
      }
    }
    // 초벌 완료 팝업이 열려있고 1번 바스켓이 비어있으면 깜박거림 시작 (down.png와 동일한 타이밍)
    final shouldHighlight =
        widget.slotNumber == 0 &&
        widget.isPreFryComplete &&
        widget.isDialogOpen &&
        widget.basketState.isEmpty;
    if (shouldHighlight) {
      _startBlinkController();
    }
  }

  @override
  void didUpdateWidget(SlotCard oldWidget) {
    super.didUpdateWidget(oldWidget);

    // 초벌 완료 팝업 상태 변경 시 깜박거림 시작/중지
    final shouldHighlight =
        widget.slotNumber == 0 &&
        widget.isPreFryComplete &&
        widget.isDialogOpen &&
        widget.basketState.isEmpty;
    final oldShouldHighlight =
        oldWidget.slotNumber == 0 &&
        oldWidget.isPreFryComplete &&
        oldWidget.isDialogOpen &&
        oldWidget.basketState.isEmpty;

    if (shouldHighlight && !oldShouldHighlight) {
      _startBlinkController();
    } else if (!shouldHighlight && oldShouldHighlight) {
      _stopBlinkController();
    }

    // 오버쿡 시간이나 상태가 변경되었는지 확인
    final overcookTimeChanged =
        oldWidget.basketState.overcookTime != widget.basketState.overcookTime;
    final overcookStateChanged =
        oldWidget.basketState.isOvercooking != widget.basketState.isOvercooking;
    final menuChanged =
        oldWidget.basketState.selectedMenu?.name !=
        widget.basketState.selectedMenu?.name;

    // 이동 예정 또는 꺼내기중 상태가 변경되면 깜박거림 업데이트
    if (widget.shouldBlink || widget.basketState.isOutputting) {
      if (!_isBlinking) {
        _startBlinking();
      }
    }

    // 오버쿡 상태가 변경되거나 오버쿡 시간이 변경되면 깜박거림 업데이트
    // 오버쿡 시간은 매초 업데이트되므로 매번 체크
    if (widget.basketState.isOvercooking &&
        widget.basketState.selectedMenu != null) {
      final totalCookTime = widget.basketState.selectedMenu!.cookTime;
      final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
      // 퍼센트에 맞게 오버쿡 기준 시간 계산
      final overcookLimit = ((totalCookTime * overcookPercent / 100).round())
          .clamp(1, totalCookTime);
      final isOverLimit = widget.basketState.overcookTime >= overcookLimit;

      // 오버쿡 시간이 변경되었거나 메뉴가 변경되었을 때만 깜박임 상태 업데이트
      // 오버쿡 시간은 매초 업데이트되므로 매번 체크하여 퍼센트 기준에 맞게 깜박임
      if (overcookTimeChanged || overcookStateChanged || menuChanged) {
        if (isOverLimit) {
          // 퍼센트 기준 시간을 넘었으면 깜박임 시작
          if (!_isBlinking) {
            _startBlinking();
          }
        } else {
          // 오버쿡 중이지만 퍼센트 기준 시간을 넘지 않았으면 깜박임 중지 (이동 예정이 아닐 때만)
          if (_isBlinking && !widget.shouldBlink) {
            _stopBlinking();
          }
        }
      }
    } else {
      // 오버쿡이 아니고 이동 예정/꺼내기중도 아니면 깜박임 중지
      if (_isBlinking &&
          !widget.shouldBlink &&
          !widget.basketState.isOutputting) {
        _stopBlinking();
      }
    }
  }

  void _startBlinking() {
    if (_blinkTimer != null) return;
    _blinkTimer = Timer.periodic(const Duration(milliseconds: 1000), (timer) {
      if (mounted) {
        setState(() {
          _isBlinking = !_isBlinking;
        });
      }
    });
  }

  void _stopBlinking({bool updateState = true}) {
    _blinkTimer?.cancel();
    _blinkTimer = null;
    if (updateState && mounted) {
      setState(() {
        _isBlinking = false;
      });
    } else {
      _isBlinking = false;
    }
  }

  // down.png와 동일한 타이밍의 깜빡거림 (AnimationController 사용)
  void _startBlinkController() {
    if (_blinkController.isAnimating) return;
    setState(() {
      _isBlinking = true;
    });
    _blinkController.repeat(reverse: true);
  }

  void _stopBlinkController() {
    if (!_blinkController.isAnimating) return;
    setState(() {
      _isBlinking = false;
    });
    _blinkController.stop();
    _blinkController.reset();
  }

  @override
  void dispose() {
    // dispose 시에는 setState를 호출하지 않음
    _blinkTimer?.cancel();
    _blinkTimer = null;
    _isBlinking = false;
    _blinkController.dispose();
    super.dispose();
  }

  Widget _buildStatusBadge({
    required String label,
    required bool isCompleted,
    required bool isActive,
  }) {
    final Color color = isCompleted
        ? const Color(0xFF2E7D32)
        : isActive
        ? const Color(0xFF1565C0)
        : const Color(0xFF9E9E9E);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 12 * widget.scale,
        vertical: 5 * widget.scale,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isCompleted || isActive ? 0.15 : 0.10),
        borderRadius: BorderRadius.circular(8 * widget.scale),
        border: Border.all(
          color: isCompleted || isActive ? color : const Color(0xFFBDBDBD),
          width: 2,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 30 * widget.scale,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  String _formatTime(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  int _calculateCookProgress() {
    if (widget.basketState.selectedMenu == null ||
        widget.basketState.cookRemainingTime == 0) {
      return 0;
    }
    final totalCookTime = widget.basketState.selectedMenu!.cookTime;
    final remainingTime = widget.basketState.cookRemainingTime;
    final progress = ((totalCookTime - remainingTime) / totalCookTime * 100)
        .round();
    return progress.clamp(0, 100);
  }

  @override
  Widget build(BuildContext context) {
    // 카드 색상 결정: 사용불가 > 이동중(1번) > 곧 도착 예정(타겟) > 예약됨 > 메뉴 있음 > 비어있음
    final Color cardColor;
    final isReserved =
        widget.basketState.isWaiting ||
        widget.basketState.isArrivingSoon ||
        widget.basketState.pendingMoveTo != null;

    if (widget.basketState.isUnavailable) {
      // 사용불가 상태 (로봇팔 돌아오는 중): 회색
      cardColor = const Color(0xFFBDBDBD);
    } else if (widget.basketState.isMoving && widget.slotNumber == 0) {
      // 1번 바스켓 이동 중: 연한 빨간색 (내용물 빠지는 중)
      cardColor = const Color(0xFFFFCDD2); // 연한 빨간색 (Red 100)
    } else if (widget.basketState.isArrivingSoon) {
      // 타겟 바스켓 곧 도착 예정: 연한 초록색 (노란색과 구분)
      cardColor = const Color(0xFFE8F5E9); // 연한 초록색
    } else if (widget.slotNumber == 0 &&
        widget.basketState.pendingMoveTo != null &&
        !widget.basketState.isMoving) {
      // 1번 바스켓 이동 예약됨 (보내는 쪽): 연한 주황색 계열
      cardColor = const Color(0xFFFFE0B2); // 연한 주황색
    } else if (isReserved) {
      // 타겟 바스켓 (받는 쪽 예약됨): 연한 노란색
      cardColor = const Color(0xFFFFF59D); // 연한 노란색
    } else if (!widget.basketState.isEmpty) {
      // 메뉴가 들어가 있으면 항상 교촌 노란색
      cardColor = const Color(0xFFFFD700);
    } else {
      // 비어있으면 회색 (1번 바스켓 포함)
      cardColor = const Color(0xFFE5E5E5);
    }

    // 바스켓이 비워질 때는 즉시 색상 변경 (애니메이션 없음)
    final bool isEmptyTransition = widget.basketState.isEmpty;

    // 초벌 완료 팝업이 열려있을 때 1번 바스켓 강조 표시
    final bool shouldHighlight =
        widget.slotNumber == 0 &&
        widget.isPreFryComplete &&
        widget.isDialogOpen;
    // 꺼내기중 테두리 깜빡임 (노란색 카드 유지, 테두리만 주황 깜빡)
    final bool isOutputBlink = widget.basketState.isOutputting && _isBlinking;
    final Color borderColor = shouldHighlight
        ? const Color(0xFFF44336) // 빨간색
        : isOutputBlink
        ? const Color(0xFFFF9800) // 주황색 테두리 깜빡임
        : const Color(0xFF000000); // 검은색
    final double borderWidth = widget.basketState.isOutputting ? 5 : 2;
    // 꺼내기중이어도 배경색은 원래 cardColor 유지 (노란색)
    final Color effectiveCardColor = cardColor;

    return AnimatedOpacity(
      opacity: widget.shouldBlink && _isBlinking ? 0.3 : 1.0,
      duration: const Duration(milliseconds: 1000),
      child: AnimatedContainer(
        // 바스켓이 비어있을 때는 애니메이션 없이 즉시 변경
        duration: isEmptyTransition
            ? Duration.zero
            : const Duration(milliseconds: 1000),
        width: double.infinity,
        height: 540 * widget.scale,
        decoration: BoxDecoration(
          color: effectiveCardColor,
          borderRadius: BorderRadius.circular(26 * widget.scale), // 30 * 0.87
          border: Border.all(color: borderColor, width: borderWidth),
        ),
        padding: EdgeInsets.all(13 * widget.scale), // 15 * 0.87
        child: Column(
          crossAxisAlignment: widget.basketState.isUnavailable
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          mainAxisAlignment: widget.basketState.isUnavailable
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          mainAxisSize: MainAxisSize.max,
          children: [
            // 사용불가 상태일 때는 메시지만 가운데 표시
            if (widget.basketState.isUnavailable)
              Center(
                child: Text(
                  widget.basketState.pendingMoveTo != null
                      ? '사용불가\n(바스켓 돌아오는 중)'
                      : '사용불가',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 39 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFF44336),
                  ),
                ),
              )
            else ...[
              // 슬롯 번호
              Text(
                '${widget.slotNumber + 1}번 바스켓',
                style: TextStyle(
                  fontSize: 42 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color:
                      (widget.slotNumber == 0 &&
                          widget.isPreFryComplete &&
                          widget.isDialogOpen)
                      ? const Color(0xFFF44336)
                      : const Color(0xFF000000),
                ),
              ),
              SizedBox(height: 5 * widget.scale), // 바스켓명과 메뉴 정보 사이 간격
              // 메뉴 정보
              widget.basketState.selectedMenu?.name != null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.basketState.selectedMenu!.displayName
                              .replaceAll(' + ', '\n'),
                          textAlign: TextAlign.left,
                          style: TextStyle(
                            fontSize: 48 * widget.scale, // 50 * 0.87
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF000000),
                          ),
                        ),
                        // 반반 메뉴일 때 부가 라벨
                        if (widget.basketState.selectedMenu!.name.contains(
                          '+ 반반',
                        ))
                          Padding(
                            padding: EdgeInsets.only(top: 2 * widget.scale),
                            child: Text(
                              widget.basketState.selectedMenu!.name.startsWith(
                                    '한마리',
                                  )
                                  ? '[메뉴확인]'
                                  : '[간장/레드]',
                              style: TextStyle(
                                fontSize: 28 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF000000),
                              ),
                            ),
                          ),
                      ],
                    )
                  : (shouldHighlight
                        ? AnimatedBuilder(
                            animation: _blinkController,
                            builder: (context, child) {
                              final opacity = _isBlinking
                                  ? _blinkController.value
                                  : 1.0;
                              return Opacity(
                                opacity: opacity,
                                child: Text(
                                  '투입해주세요',
                                  textAlign: TextAlign.left,
                                  style: TextStyle(
                                    fontSize: 48 * widget.scale, // 50 * 0.87
                                    fontWeight: FontWeight.bold,
                                    color: const Color(
                                      0xFFF44336,
                                    ), // 초벌 완료 팝업 시 빨간색
                                  ),
                                ),
                              );
                            },
                          )
                        : Text(
                            '비어있음',
                            textAlign: TextAlign.left,
                            style: TextStyle(
                              fontSize: 48 * widget.scale, // 50 * 0.87
                              fontWeight: FontWeight.bold,
                              color: const Color(0xFF9E9E9E),
                            ),
                          )),
            ],
            // 사용불가가 아닐 때만 다른 상태 메시지들 표시
            if (!widget.basketState.isUnavailable) ...[
              // 이동중 상태 표시 (1번 바스켓)
              if (widget.basketState.isMoving)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale),
                  child: Text(
                    widget.basketState.isStopped
                        ? '이동 중단'
                        : '${widget.basketState.pendingMoveTo ?? "?"}번 이동중',
                    textAlign: TextAlign.left,
                    style: TextStyle(
                      fontSize: 43 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: widget.basketState.isStopped
                          ? const Color(0xFFD32F2F)
                          : const Color(0xFF1976D2), // 파란색
                    ),
                  ),
                ),
              // 곧 도착 예정 상태 표시 (목적지 바스켓) - 메뉴가 없을 때만 표시
              if (widget.basketState.isArrivingSoon &&
                  widget.basketState.isEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    '곧 도착 예정',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale, // 45 * 0.87
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF4CAF50),
                    ),
                  ),
                ),
              // 예약됨 상태 표시 (목적지 바스켓 - MOVE_START를 받았을 때)
              if (widget.basketState.isWaiting &&
                  !widget.basketState.isArrivingSoon &&
                  widget.basketState.isEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    '예약됨 (이동 예정)',
                    style: TextStyle(
                      fontSize: 43 * widget.scale, // 45 * 0.87
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFFE65100),
                    ),
                  ),
                ),
              // 대기중 상태 표시 (기타)
              if (widget.basketState.isWaiting &&
                  !widget.basketState.isArrivingSoon &&
                  !widget.basketState.isEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    '대기중',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale, // 45 * 0.87
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFFFF9800),
                    ),
                  ),
                ),
              // 이동 예정 상태 표시 (MOVE_MOTION_START 전)
              if (widget.basketState.pendingMoveTo != null &&
                  !widget.basketState.isMoving)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    '${widget.basketState.pendingMoveTo}번으로 이동 예정',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 39 * widget.scale, // 40 * 0.87
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF2196F3),
                    ),
                  ),
                ),
              // 흔들기 중 상태 표시
              if (widget.basketState.isShaking &&
                  !widget.basketState.isOutputting)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale),
                  child: Text(
                    widget.basketState.isStopped ? '흔들기 중단' : '흔들기 중',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: widget.basketState.isStopped
                          ? const Color(0xFFD32F2F)
                          : const Color(0xFF1976D2),
                    ),
                  ),
                ),
              // 꺼내기 대기 상태 표시 (큐에 OUTPUT 명령어 있음)
              if (widget.basketState.isOutputQueued &&
                  !widget.basketState.isOutputting)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale),
                  child: Text(
                    '꺼내기 대기',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFFFF9800), // 주황색
                    ),
                  ),
                ),
              // 꺼내기중 상태 표시
              if (widget.basketState.isOutputting)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    widget.basketState.isStopped ? '꺼내기 중단' : '꺼내기중',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale, // 45 * 0.87
                      fontWeight: FontWeight.bold,
                      color: widget.basketState.isStopped
                          ? const Color(0xFFD32F2F)
                          : const Color(0xFF1976D2),
                    ),
                  ),
                ),
              // 정리중 상태 표시
              if (widget.basketState.isInitializing)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale), // 10 * 0.87
                  child: Text(
                    widget.basketState.isStopped ? '정리 중단' : '정리중',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale, // 45 * 0.87
                      fontWeight: FontWeight.bold,
                      color: widget.basketState.isStopped
                          ? const Color(0xFFD32F2F)
                          : const Color(0xFFF57C00),
                    ),
                  ),
                ),
              // 그립테스트(청소) 상태 표시
              if (widget.basketState.isCleaning)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale),
                  child: Text(
                    widget.basketState.isStopped ? '그립테스트 중단' : '그립테스트 중',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: widget.basketState.isStopped
                          ? const Color(0xFFD32F2F)
                          : const Color(0xFF00897B),
                    ),
                  ),
                ),
              if (widget.basketState.isCleaningDone)
                Padding(
                  padding: EdgeInsets.only(top: 9 * widget.scale),
                  child: Text(
                    '그립테스트 완료',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 43 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF2E7D32),
                    ),
                  ),
                ),
            ],
            // 사용불가가 아닐 때만 Spacer와 퍼센트/타이머 표시
            if (!widget.basketState.isUnavailable) ...[
              const Spacer(),
              // 퍼센트와 남은 시간을 우측 정렬하기 위한 Column (우측에 완전히 붙이기)
              Align(
                alignment: Alignment.centerRight,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 흔들기 배지 (퍼센트 위 한 행)
                    if (widget.basketState.selectedMenu != null &&
                        widget.basketState.cookRemainingTime >= 0)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildStatusBadge(
                            label: '흔들기',
                            isCompleted: widget.basketState.hasShakingCompleted,
                            isActive: widget.basketState.isShaking,
                          ),
                        ],
                      ),
                    // 조리 진행률 (퍼센트)
                    if (widget.basketState.selectedMenu != null &&
                        widget.basketState.cookRemainingTime >= 0)
                      Text(
                        '${widget.basketState.isOvercooking ? 100 : _calculateCookProgress()}%',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 57 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFFF44336),
                        ),
                      ),
                    // 오버쿡 표시 (기준 시간 전: 검은색, 기준 시간 이후: 빨간색 깜박)
                    if (widget.basketState.isOvercooking)
                      Padding(
                        padding: EdgeInsets.only(
                          top: 9 * widget.scale,
                        ), // 10 * 0.87
                        child: Builder(
                          builder: (context) {
                            final totalCookTime =
                                widget.basketState.selectedMenu!.cookTime;
                            final overcookPercent =
                                ConfigService.getGlobalOvercookTimePercent();
                            final overcookLimit =
                                (totalCookTime * overcookPercent / 100).round();
                            final isOverLimit =
                                widget.basketState.overcookTime >=
                                overcookLimit;
                            final shouldBlink = isOverLimit && _isBlinking;

                            // 3% 미만: "완료" (녹색, 시간 미표시), 3% 이상: "오버쿡 +MM:SS" (빨간색 깜박)
                            if (!isOverLimit) {
                              return Text(
                                '완료',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 43 * widget.scale,
                                  fontWeight: FontWeight.bold,
                                  color: const Color(0xFF2E7D32),
                                ),
                              );
                            }

                            return AnimatedOpacity(
                              opacity: shouldBlink ? 0.0 : 1.0,
                              duration: const Duration(milliseconds: 1000),
                              child: Text(
                                '오버쿡 +${_formatTime(widget.basketState.overcookTime)}',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 43 * widget.scale,
                                  fontWeight: FontWeight.bold,
                                  color: const Color(0xFFD32F2F),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    // 타이머 정보 (이동중이거나 사용불가가 아닐 때만 표시, 오버쿡 중이 아닐 때)
                    // 타이머가 정지된 상태(isCooking: false)에서도 표시 (파이썬 프로젝트와 동일)
                    if (widget.basketState.selectedMenu != null &&
                        !widget.basketState.isUnavailable &&
                        !widget.basketState.isOvercooking)
                      Text(
                        // 조리 바스켓(초벌 완료)에서는 초벌/조리 타이머 표시
                        // 파이썬 프로젝트와 동일하게 "남은시간 : MM:SS" 형식 사용
                        widget.basketState.isPreFrying ||
                                widget.basketState.preFryRemainingTime > 0
                            ? '초벌 : ${_formatTime(widget.basketState.preFryRemainingTime)} / 남은시간 : ${_formatTime(widget.basketState.cookRemainingTime)}'
                            : '남은시간 : ${_formatTime(widget.basketState.cookRemainingTime)}',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 43 * widget.scale, // 오버쿡과 동일한 크기
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF000000),
                        ),
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
