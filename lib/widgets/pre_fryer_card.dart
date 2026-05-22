import 'dart:async';
import 'package:flutter/material.dart';
import '../models/fryer_state.dart';
import '../services/config_service.dart';

class PreFryerCard extends StatefulWidget {
  final String title;
  final double scale;
  final double width;
  final FryerState? fryerState;
  final bool isBasket1Empty;
  final bool isPreFryPopupDelayed; // 초벌 30초 메뉴 딜레이 중
  final bool isPreFryDelayDone; // 30초 딜레이 완료 (바스켓1 대기용)
  final VoidCallback? onCancel;

  const PreFryerCard({
    super.key,
    required this.title,
    required this.scale,
    required this.width,
    this.fryerState,
    this.isBasket1Empty = true,
    this.isPreFryPopupDelayed = false,
    this.isPreFryDelayDone = false,
    this.onCancel,
  });

  @override
  State<PreFryerCard> createState() => _PreFryerCardState();
}

class _PreFryerCardState extends State<PreFryerCard> {
  bool _showCancelConfirm = false;
  String? _previousMenuName; // 이전 메뉴 이름 추적
  Timer? _blinkTimer;
  bool _isBlinking = false;
  Timer? _separateBlinkTimer; // 제품 분리중 + 초벌 경과시간 공용 깜빡임 타이머
  bool _separateBlinkVisible = true;
  Timer? _completedBlinkTimer; // 사이드 완료 깜박임 타이머
  bool _completedBlinkVisible = true;

  @override
  void initState() {
    super.initState();
    _checkAndStartBlinking();
  }

  @override
  void didUpdateWidget(PreFryerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 메뉴가 변경되면 취소 확인 상태 초기화
    final currentMenuName = widget.fryerState?.selectedMenu?.name;
    if (_previousMenuName != currentMenuName) {
      if (_showCancelConfirm) {
        setState(() {
          _showCancelConfirm = false;
        });
      }
      _previousMenuName = currentMenuName;
    }
    // 오버쿡 상태 변경 시 깜박임 체크
    _checkAndStartBlinking();
    // 제품 분리중 + 초벌 경과시간 깜빡임 체크
    _checkSeparateBlinking();
    // 사이드 완료 깜박임 체크
    _checkCompletedBlinking();
  }

  void _checkAndStartBlinking() {
    final isManualFryer = widget.title == '수동 조리 튀김기';
    if (!isManualFryer) return;

    final isOvercooking = widget.fryerState?.isOvercooking ?? false;
    final hasMenu = widget.fryerState?.selectedMenu != null;

    if (isOvercooking && hasMenu) {
      final totalCookTime = widget.fryerState!.selectedMenu!.cookTime;
      final overcookPercent = ConfigService.getGlobalOvercookTimePercent();
      final overcookLimit = ((totalCookTime * overcookPercent / 100).round())
          .clamp(1, totalCookTime);

      if (widget.fryerState!.overcookTime >= overcookLimit) {
        if (!_isBlinking) {
          _startBlinking();
        }
      } else {
        if (_isBlinking) {
          _stopBlinking();
        }
      }
    } else {
      if (_isBlinking) {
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

  void _checkSeparateBlinking() {
    final isElapsed =
        widget.fryerState != null &&
        !widget.fryerState!.isPreFrying &&
        widget.fryerState!.preFryElapsedTime > 0;
    final needsBlink = widget.isPreFryPopupDelayed || isElapsed;
    if (needsBlink) {
      if (_separateBlinkTimer == null) {
        _separateBlinkVisible = true;
        _separateBlinkTimer = Timer.periodic(
          const Duration(milliseconds: 500),
          (timer) {
            if (mounted) {
              setState(() {
                _separateBlinkVisible = !_separateBlinkVisible;
              });
            }
          },
        );
      }
    } else {
      _separateBlinkTimer?.cancel();
      _separateBlinkTimer = null;
      _separateBlinkVisible = true;
    }
  }

  void _checkCompletedBlinking() {
    final isCompleted = widget.fryerState?.isCompleted ?? false;
    if (isCompleted) {
      if (_completedBlinkTimer == null) {
        _completedBlinkTimer = Timer.periodic(
          const Duration(milliseconds: 300),
          (timer) {
            if (mounted) {
              setState(() {
                _completedBlinkVisible = !_completedBlinkVisible;
              });
            }
          },
        );
      }
    } else {
      _completedBlinkTimer?.cancel();
      _completedBlinkTimer = null;
      _completedBlinkVisible = true;
    }
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _blinkTimer = null;
    _isBlinking = false;
    _completedBlinkTimer?.cancel();
    _separateBlinkTimer?.cancel();
    _separateBlinkTimer = null;
    super.dispose();
  }

  String _formatTime(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  int _calculateCookProgress() {
    if (widget.fryerState?.selectedMenu == null ||
        widget.fryerState!.cookRemainingTime == 0) {
      return 0;
    }
    final totalCookTime = widget.fryerState!.selectedMenu!.cookTime;
    final remainingTime = widget.fryerState!.cookRemainingTime;
    final progress = ((totalCookTime - remainingTime) / totalCookTime * 100)
        .round();
    return progress.clamp(0, 100);
  }

  @override
  Widget build(BuildContext context) {
    final isSideOnly = widget.title == '사이드 전용';
    final hasMenu = widget.fryerState?.selectedMenu != null;
    final isManualFryer = widget.title == '수동 조리 튀김기';

    final isCompleted = widget.fryerState?.isCompleted ?? false;
    // 카드 색상: 메뉴 있으면 노란색, 비어있으면 회색 (완료 시에도 노란색 유지)
    final Color backgroundColor = hasMenu
        ? const Color(0xFFFFD700) // 교촌 노란색 (골드)
        : const Color(0xFFE5E5E5); // 비어있을 때 회색

    return Stack(
      clipBehavior: Clip.none,
      children: [
        AnimatedOpacity(
          opacity: isCompleted ? (_completedBlinkVisible ? 1.0 : 0.2) : 1.0,
          duration: const Duration(milliseconds: 300),
          child: Container(
            width: widget.width,
            height: 490 * widget.scale,
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(30 * widget.scale),
              border: Border.all(color: const Color(0xFF000000), width: 1),
            ),
            padding: EdgeInsets.all(10 * widget.scale),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // 상단: 제목과 메뉴 정보
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 제목과 취소 버튼을 같은 Row에 배치 (제목은 좌측, 취소 버튼은 우측)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // 제목
                              Text(
                                widget.title,
                                style: TextStyle(
                                  fontSize:
                                      42 * widget.scale, // 35 → 38 (조금 크게)
                                  fontWeight: FontWeight.bold,
                                  color: const Color(0xFF000000),
                                ),
                              ),
                              SizedBox(height: 5 * widget.scale),
                              // 비어있음 또는 메뉴 정보
                              Text(
                                (widget.fryerState?.selectedMenu?.displayName ??
                                        '비어있음')
                                    .replaceAll(' + ', '\n'),
                                style: TextStyle(
                                  fontSize: (isManualFryer || isSideOnly)
                                      ? 44 * widget.scale
                                      : 50 * widget.scale, // 조리 카드와 동일
                                  fontWeight: FontWeight.bold,
                                  color: hasMenu
                                      ? const Color(0xFF000000)
                                      : const Color(
                                          0xFF9E9E9E,
                                        ), // 비어있음일 때 조리 카드와 동일한 회색
                                ),
                              ),
                              // 반반 메뉴일 때 부가 라벨
                              if (hasMenu &&
                                  (widget.fryerState?.selectedMenu?.name
                                          .contains('+ 반반') ??
                                      false))
                                Padding(
                                  padding: EdgeInsets.only(
                                    top: 2 * widget.scale,
                                  ),
                                  child: Text(
                                    widget.fryerState!.selectedMenu!.name
                                            .startsWith('한마리')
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
                          ),
                        ),
                        // 취소 버튼 (우측 정렬) - 수동 조리 튀김기 또는 사이드 전용이고 메뉴가 있고 (초벌 진행 중이거나 조리 진행 중일 때) 표시
                        if ((isManualFryer || isSideOnly) &&
                            hasMenu &&
                            !_showCancelConfirm &&
                            (widget.fryerState!.isPreFrying ||
                                widget.fryerState!.isCooking))
                          ElevatedButton(
                            onPressed: () {
                              setState(() {
                                _showCancelConfirm = true;
                              });
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFFDC3545),
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(
                                horizontal: 20 * widget.scale,
                                vertical: 10 * widget.scale,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  15 * widget.scale,
                                ),
                                side: const BorderSide(
                                  color: Color(0xFF000000),
                                  width: 2,
                                ),
                              ),
                            ),
                            child: Text(
                              '취소',
                              style: TextStyle(
                                fontSize: 39 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        // 취소 확인 버튼들 (확인 화면) - 우측 정렬, 세로 배치 (초벌 진행 중이거나 조리 진행 중일 때)
                        if ((isManualFryer || isSideOnly) &&
                            hasMenu &&
                            _showCancelConfirm &&
                            (widget.fryerState!.isPreFrying ||
                                widget.fryerState!.isCooking))
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              // 뒤로 버튼
                              ElevatedButton(
                                onPressed: () {
                                  setState(() {
                                    _showCancelConfirm = false;
                                  });
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF6C757D),
                                  foregroundColor: Colors.white,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 20 * widget.scale,
                                    vertical: 10 * widget.scale,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      15 * widget.scale,
                                    ),
                                    side: const BorderSide(
                                      color: Color(0xFF000000),
                                      width: 2,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  '뒤로',
                                  style: TextStyle(
                                    fontSize: 39 * widget.scale,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              SizedBox(height: 10 * widget.scale),
                              // 확인 버튼
                              ElevatedButton(
                                onPressed: () {
                                  if (widget.onCancel != null) {
                                    widget.onCancel!();
                                  }
                                  setState(() {
                                    _showCancelConfirm = false;
                                  });
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFDC3545),
                                  foregroundColor: Colors.white,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 20 * widget.scale,
                                    vertical: 10 * widget.scale,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      15 * widget.scale,
                                    ),
                                    side: const BorderSide(
                                      color: Color(0xFF000000),
                                      width: 2,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  '확인',
                                  style: TextStyle(
                                    fontSize: 39 * widget.scale,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    SizedBox(height: 10 * widget.scale),
                    // 상태 메시지 (초벌 완료 후)
                    if (isManualFryer &&
                        widget.fryerState?.selectedMenu != null &&
                        !widget.fryerState!.isPreFrying &&
                        widget.fryerState!.preFryRemainingTime == 0 &&
                        (widget.isBasket1Empty ||
                            widget.isPreFryPopupDelayed ||
                            widget.isPreFryDelayDone))
                      Padding(
                        padding: EdgeInsets.only(bottom: 10 * widget.scale),
                        child: AnimatedOpacity(
                          opacity:
                              (widget.isPreFryPopupDelayed &&
                                  !_separateBlinkVisible)
                              ? 0.0
                              : 1.0,
                          duration: const Duration(milliseconds: 300),
                          child: Text(
                            widget.isPreFryPopupDelayed ? '제품 분리중' : '이동 대기중',
                            style: TextStyle(
                              fontSize: 39 * widget.scale,
                              fontWeight: FontWeight.bold,
                              color: widget.isPreFryPopupDelayed
                                  ? const Color(0xFFF44336)
                                  : Colors.blue,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                // 하단: 퍼센트와 타이머 정보 (우측 정렬, 우측에 완전히 붙이기)
                Align(
                  alignment: Alignment.centerRight,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 조리 완료 표시 (오버쿡 시간) — 일반 진행률 퍼센트는 아래 시간 영역으로 이동됨
                      if (widget.fryerState?.selectedMenu != null &&
                          isCompleted)
                        Padding(
                          padding: EdgeInsets.only(bottom: 9 * widget.scale),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                '완료 ${_formatTime(widget.fryerState!.overcookTime)}',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 43 * widget.scale,
                                  fontWeight: FontWeight.bold,
                                  color: const Color(0xFFE74C3C),
                                ),
                              ),
                            ],
                          ),
                        ),
                      // 오버쿡 진행 중일 때는 기존처럼 퍼센트를 상단에 표시
                      if (widget.fryerState?.selectedMenu != null &&
                          widget.fryerState!.isOvercooking &&
                          !isCompleted)
                        Padding(
                          padding: EdgeInsets.only(bottom: 9 * widget.scale),
                          child: Text(
                            '${_calculateCookProgress()}%',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: 57 * widget.scale,
                              fontWeight: FontWeight.bold,
                              color: Colors.red,
                            ),
                          ),
                        ),
                      // 오버쿡 표시 (사이드 전용은 제외 - 완료 영역에서 표시)
                      if (widget.fryerState?.selectedMenu != null &&
                          widget.fryerState!.isOvercooking &&
                          !isSideOnly)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: 9 * widget.scale,
                          ), // 10 * 0.87
                          child: Builder(
                            builder: (context) {
                              final totalCookTime =
                                  widget.fryerState!.selectedMenu!.cookTime;
                              final overcookPercent =
                                  ConfigService.getGlobalOvercookTimePercent();
                              final overcookLimit =
                                  ((totalCookTime * overcookPercent / 100)
                                          .round())
                                      .clamp(1, totalCookTime);
                              final isOverLimit =
                                  widget.fryerState!.overcookTime >=
                                  overcookLimit;
                              final shouldBlink = isOverLimit && _isBlinking;

                              return AnimatedOpacity(
                                opacity: shouldBlink
                                    ? 0.0
                                    : 1.0, // 조리 카드와 동일하게 완전히 사라졌다 나타남
                                duration: const Duration(
                                  milliseconds: 1000,
                                ), // 조리 카드와 동일하게 1초
                                child: Text(
                                  '오버쿡 +${_formatTime(widget.fryerState!.overcookTime)}',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize:
                                        43 *
                                        widget.scale, // 조리 카드와 동일 (32/35 → 39)
                                    fontWeight: FontWeight.bold,
                                    color: isOverLimit
                                        ? const Color(
                                            0xFFD32F2F,
                                          ) // 조리 카드와 동일한 빨간색
                                        : const Color(
                                            0xFF000000,
                                          ), // 검은색 (기준점 전)
                                  ),
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              );
                            },
                          ),
                        ),
                      // 타이머 정보 (오버쿡 중이 아닐 때만 표시, 파이썬 프로젝트와 동일하게 "남은시간 : MM:SS" 형식 사용)
                      // 사이드는 초벌 시간이 없으므로 "남은시간"만 표시
                      // 사이드 전용 완료 시 꺼내기 버튼
                      if (isCompleted)
                        Column(
                          children: [
                            Text(
                              '조리 완료',
                              style: TextStyle(
                                fontSize: 48 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 10 * widget.scale),
                            SizedBox(
                              width: double.infinity,
                              height: 80 * widget.scale,
                              child: AnimatedOpacity(
                                opacity: _completedBlinkVisible ? 1.0 : 0.3,
                                duration: const Duration(milliseconds: 300),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE74C3C),
                                    borderRadius: BorderRadius.circular(
                                      20 * widget.scale,
                                    ),
                                  ),
                                  child: Material(
                                    color: Colors.transparent,
                                    child: InkWell(
                                      onTap: () => widget.onCancel?.call(),
                                      borderRadius: BorderRadius.circular(
                                        20 * widget.scale,
                                      ),
                                      child: Center(
                                        child: Text(
                                          '꺼내기',
                                          style: TextStyle(
                                            fontSize: 43 * widget.scale,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      if (widget.fryerState?.selectedMenu != null &&
                          !widget.fryerState!.isOvercooking &&
                          !isCompleted)
                        Padding(
                          padding: EdgeInsets.only(bottom: 9 * widget.scale),
                          child: Builder(
                            builder: (context) {
                              final isElapsed =
                                  !isSideOnly &&
                                  widget.fryerState!.preFryRemainingTime == 0 &&
                                  widget.fryerState!.preFryElapsedTime > 0;
                              if (isSideOnly) {
                                // 사이드 전용은 초벌이 없어 한 줄짜리 → 좌: 시간, 우: 퍼센트
                                return SizedBox(
                                  width: double.infinity,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '남은시간 : ${_formatTime(widget.fryerState!.cookRemainingTime)}',
                                        style: TextStyle(
                                          fontSize: 43 * widget.scale,
                                          fontWeight: FontWeight.bold,
                                          color: const Color(0xFF000000),
                                        ),
                                      ),
                                      SizedBox(height: 4 * widget.scale),
                                      Text(
                                        '${_calculateCookProgress()}%',
                                        style: TextStyle(
                                          fontSize: 57 * widget.scale,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.red,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }
                              final baseStyle = TextStyle(
                                fontSize: 43 * widget.scale,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF000000),
                              );
                              // 좌: 초벌/남은시간 두 줄, 우: 퍼센트 (카드 너비 가득)
                              return SizedBox(
                                width: double.infinity,
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        AnimatedOpacity(
                                          opacity:
                                              (isElapsed &&
                                                  !_separateBlinkVisible)
                                              ? 0.0
                                              : 1.0,
                                          duration: const Duration(
                                            milliseconds: 300,
                                          ),
                                          child: Text(
                                            '초벌시간 : ${isElapsed ? '+${_formatTime(widget.fryerState!.preFryElapsedTime)}' : _formatTime(widget.fryerState!.preFryRemainingTime)}',
                                            style: isElapsed
                                                ? baseStyle.copyWith(
                                                    color: const Color(
                                                      0xFFF44336,
                                                    ),
                                                  )
                                                : baseStyle,
                                          ),
                                        ),
                                        Text(
                                          '남은시간 : ${_formatTime(widget.fryerState!.cookRemainingTime)}',
                                          style: baseStyle,
                                        ),
                                      ],
                                    ),
                                    Text(
                                      '${_calculateCookProgress()}%',
                                      style: TextStyle(
                                        fontSize: 57 * widget.scale,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.red,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
