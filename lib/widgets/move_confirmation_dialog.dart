import 'dart:async';
import 'package:flutter/material.dart';
import '../config/menu_config.dart';
import '../services/sound_service.dart';

class MoveConfirmationDialog extends StatefulWidget {
  final double scale;
  final String menuName;
  final int targetBasketNumber;
  final bool isDelayedPopup; // 초벌 30초 메뉴 딜레이 팝업
  final bool autoConfirm; // 매크로 실행 중: 음성 후 자동 확인

  const MoveConfirmationDialog({
    super.key,
    required this.scale,
    required this.menuName,
    required this.targetBasketNumber,
    this.isDelayedPopup = false,
    this.autoConfirm = false,
  });

  @override
  State<MoveConfirmationDialog> createState() => _MoveConfirmationDialogState();
}

class _MoveConfirmationDialogState extends State<MoveConfirmationDialog>
    with TickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<Offset> _slideAnimation;
  late AnimationController _blinkController; // 강조 텍스트 깜빡임
  Timer? _reminderTimer; // 10초마다 안내음성 반복 재생 타이머
  Timer? _autoConfirmTimer; // 매크로 시 음성 후 자동 확인 타이머
  Timer? _countdownTimer; // 카운트다운 타이머
  int _remainingSeconds = 3; // 확인 버튼 활성화까지 남은 초
  static const int _totalCountdown = 3;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 400),
      vsync: this,
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, -1.0),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeOut),
    );
    _animationController.forward();

    // 강조 텍스트 깜빡임 (0.6초 주기로 왕복)
    _blinkController = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    )..repeat(reverse: true);

    // 음성 재생 (최초 1회)
    SoundService.instance.playMoveToBasket1();

    if (widget.autoConfirm) {
      // 매크로 실행 중: 카운트다운 스킵, 음성 후 자동 확인
      _remainingSeconds = 0;
      _autoConfirmTimer = Timer(const Duration(seconds: 7), () {
        if (mounted) {
          Navigator.of(context).pop(true);
        }
      });
    } else {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {
          _remainingSeconds--;
        });
        if (_remainingSeconds <= 0) {
          timer.cancel();
        }
      });
      _reminderTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
        SoundService.instance.playMoveToBasket1();
      });
    }
  }

  @override
  void dispose() {
    _reminderTimer?.cancel();
    _autoConfirmTimer?.cancel();
    _countdownTimer?.cancel();
    _blinkController.dispose();
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      alignment: Alignment.center, // 중앙 정렬
      child: SlideTransition(
        position: _slideAnimation,
        child: Transform.translate(
          offset: Offset(0, 100 * widget.scale), // 아래로 100만큼 이동
          child: Container(
            width: 1000 * widget.scale, // 크기 줄임 (1200 → 1000)
            padding: EdgeInsets.all(60 * widget.scale), // 패딩 줄임 (80 → 60)
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF), // 깔끔한 흰색 배경
            borderRadius: BorderRadius.circular(30 * widget.scale),
            border: Border.all(
              color: const Color(0xFF000000),
              width: 3 * widget.scale,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF000000).withValues(alpha: 0.25),
                blurRadius: 20 * widget.scale,
                spreadRadius: 5 * widget.scale,
                offset: Offset(0, 5 * widget.scale),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 제목 (심플하지만 강조)
              Text(
                '초벌 완료',
                style: TextStyle(
                  fontSize: 75 * widget.scale, // 줄임 (85 → 75)
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * widget.scale,
                ),
              ),
              SizedBox(height: 30 * widget.scale), // 줄임 (50 → 30)
              // 구분선
              Container(
                height: 2 * widget.scale,
                color: const Color(0xFFE0E0E0),
                margin: EdgeInsets.symmetric(vertical: 20 * widget.scale), // 줄임 (30 → 20)
              ),
              // 메시지 (3줄로 구성)
              Column(
                children: [
                  // 첫 번째 줄: 메뉴 이름 (한 줄로)
                  Text(
                    MenuConfig.swapDisplayName(widget.menuName).replaceAll(' + ', ' '),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 52 * widget.scale, // 줄임 (58 → 52)
                      fontWeight: FontWeight.w500,
                      color: const Color(0xFF333333),
                    ),
                  ),
                  SizedBox(height: 15 * widget.scale), // 줄임 (20 → 15)
                  // 두 번째 줄: 초벌 완료 메시지
                  Text(
                    '초벌이 완료되었습니다.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 52 * widget.scale, // 줄임 (58 → 52)
                      fontWeight: FontWeight.w500,
                      color: const Color(0xFF333333),
                    ),
                  ),
                  SizedBox(height: 15 * widget.scale), // 줄임 (20 → 15)
                  // 세 번째 줄: 이동 확인 메시지 (1번 바스켓 강조 + 깜빡임)
                  AnimatedBuilder(
                    animation: _blinkController,
                    builder: (context, child) {
                      final highlightOpacity = 0.3 + 0.7 * _blinkController.value;
                      return RichText(
                        textAlign: TextAlign.center,
                        text: TextSpan(
                          style: TextStyle(
                            fontSize: 52 * widget.scale,
                            fontWeight: FontWeight.w500,
                            color: const Color(0xFF333333),
                          ),
                          children: [
                            TextSpan(
                              text: '${widget.targetBasketNumber}번 바스켓',
                              style: TextStyle(
                                color: Colors.red.withValues(alpha: highlightOpacity),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            TextSpan(text: '으로'),
                          ],
                        ),
                      );
                    },
                  ),
                  SizedBox(height: 8 * widget.scale),
                  AnimatedBuilder(
                    animation: _blinkController,
                    builder: (context, child) {
                      final highlightOpacity = 0.3 + 0.7 * _blinkController.value;
                      return RichText(
                        textAlign: TextAlign.center,
                        text: TextSpan(
                          style: TextStyle(
                            fontSize: 52 * widget.scale,
                            fontWeight: FontWeight.w500,
                            color: const Color(0xFF333333),
                          ),
                          children: [
                            TextSpan(
                              text: '이동이 완료',
                              style: TextStyle(
                                color: Colors.red.withValues(alpha: highlightOpacity),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            TextSpan(text: '되었습니까?'),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
              SizedBox(height: 40 * widget.scale),
              // 카운트다운 중: 한 막대가 좌→우로 주황색으로 차오름 + 가운데 숫자
              // 완료 후: 초록색 확인 버튼
              ClipRRect(
                borderRadius: BorderRadius.circular(25 * widget.scale),
                child: Container(
                  width: double.infinity,
                  height: 120 * widget.scale,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFF000000),
                      width: 2 * widget.scale,
                    ),
                    borderRadius: BorderRadius.circular(25 * widget.scale),
                  ),
                  child: Stack(
                    children: [
                      // 베이스: 비활성 회색 / 활성 초록
                      Positioned.fill(
                        child: Container(
                          color: _remainingSeconds > 0
                              ? const Color(0xFFBDBDBD)
                              : const Color(0xFF22C55E),
                        ),
                      ),
                      // 카운트다운 중: 좌→우로 차오르는 주황색 프로그레스
                      if (_remainingSeconds > 0)
                        Positioned.fill(
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor:
                                (_totalCountdown - _remainingSeconds) /
                                _totalCountdown,
                            child: Container(
                              color: const Color(0xFFFF9800),
                            ),
                          ),
                        ),
                      // 탭 영역 + 텍스트
                      Positioned.fill(
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: _remainingSeconds > 0
                                ? null
                                : () => Navigator.of(context).pop(true),
                            child: Center(
                              child: Text(
                                _remainingSeconds > 0
                                    ? '$_remainingSeconds'
                                    : '확인',
                                style: TextStyle(
                                  fontSize: 50 * widget.scale,
                                  fontWeight: FontWeight.bold,
                                  color: const Color(0xFFFFFFFF),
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
            ],
          ),
          ),
        ),
      ),
    );
  }
}

