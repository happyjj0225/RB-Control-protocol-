import 'dart:async';
import 'package:flutter/material.dart';
import 'slot_card.dart';
import '../models/basket_state.dart';
import '../services/tcp_service.dart';
import '../services/config_service.dart';

class SlotGrid extends StatefulWidget {
  final double scale;
  final List<BasketState> basketStates;
  final bool isPreFryComplete; // 초벌 완료 상태
  final bool isDialogOpen; // 팝업이 열려있는지 여부
  final void Function(int basketIndex)? onCleanUp; // 튀김기 청소 시작
  final void Function(int basketIndex)? onCleanEnd; // 청소 끝 확인
  final void Function(int basketIndex)? onCardTap; // 조리카드 탭
  final void Function(int basketIndex)? onOutputQueued; // 꺼내기 대기 상태 설정

  const SlotGrid({
    super.key,
    required this.scale,
    required this.basketStates,
    this.isPreFryComplete = false,
    this.isDialogOpen = false,
    this.onCleanUp,
    this.onCleanEnd,
    this.onCardTap,
    this.onOutputQueued,
  });

  @override
  State<SlotGrid> createState() => _SlotGridState();
}

class _SlotGridState extends State<SlotGrid> with SingleTickerProviderStateMixin {
  Timer? _blinkTimer;
  bool _isBlinking = false;
  late AnimationController _blinkController;

  @override
  void initState() {
    super.initState();
    _blinkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    // 꺼내기 중인 바스켓이 있는지 확인 (UP.PNG용)
    final hasOutputtingBasket = widget.basketStates.any((b) => b.isOutputting);
    // 초벌 완료 팝업이 열려있으면 down.png 깜빡거림
    final shouldBlinkDown = widget.isPreFryComplete && widget.isDialogOpen;
    if (hasOutputtingBasket || shouldBlinkDown) {
      _startBlinking();
    }
  }

  @override
  void didUpdateWidget(SlotGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 꺼내기 중인 바스켓이 있는지 확인 (UP.PNG용)
    final hasOutputtingBasket = widget.basketStates.any((b) => b.isOutputting);
    
    // 초벌 완료 팝업이 열려있으면 down.png 깜빡거림
    final shouldBlinkDown = widget.isPreFryComplete && widget.isDialogOpen;
    
    // 꺼내기 중인 바스켓이 있으면 깜빡거림 (UP.PNG만)
    if (hasOutputtingBasket) {
      if (!_isBlinking) {
        _startBlinking();
      }
    } else if (shouldBlinkDown) {
      // 초벌 완료 팝업이 열려있으면 down.png 깜빡거림
      if (!_isBlinking) {
        _startBlinking();
      }
    } else {
      if (_isBlinking) {
        _stopBlinking();
      }
    }
    
    // 디버그 로그
    if (oldWidget.isDialogOpen != widget.isDialogOpen || 
        oldWidget.isPreFryComplete != widget.isPreFryComplete) {
      final timestamp = DateTime.now().toString().substring(11, 19);
      debugPrint('[$timestamp] 🔍 [화살표 디버그] 상태 변경:');
      debugPrint('  - isDialogOpen: ${oldWidget.isDialogOpen} → ${widget.isDialogOpen}');
      debugPrint('  - isPreFryComplete: ${oldWidget.isPreFryComplete} → ${widget.isPreFryComplete}');
      debugPrint('  - hasOutputtingBasket: $hasOutputtingBasket');
      debugPrint('  - shouldBlinkDown: $shouldBlinkDown');
      debugPrint('  - _isBlinking: $_isBlinking');
    }
  }

  void _startBlinking() {
    if (_isBlinking) return;
    setState(() {
      _isBlinking = true;
    });
    _blinkController.repeat(reverse: true);
  }

  void _stopBlinking() {
    if (!_isBlinking) return;
    setState(() {
      _isBlinking = false;
    });
    _blinkController.stop();
    _blinkController.reset();
  }

  // UP.PNG 화살표 위젯 (꺼내기 중일 때만 깜박거림)
  Widget _buildUpArrow() {
    // 꺼내기 중인 바스켓이 있는지 확인 (UP.PNG는 꺼내기 중일 때만 깜박임)
    final hasOutputtingBasket = widget.basketStates.any((b) => b.isOutputting);
    
    if (hasOutputtingBasket) {
      return AnimatedBuilder(
        animation: _blinkController,
        builder: (context, child) {
          final opacity = _blinkController.value;
          return Opacity(
            opacity: opacity,
            child: ColorFiltered(
              // 깜박거릴 때 주황색으로 변경 (DOWN.PNG와 동일)
              colorFilter: const ColorFilter.mode(
                Color(0xFFFF9800), // 주황색
                BlendMode.srcIn,
              ),
              child: Image.asset(
                'assets/images/up.png',
                width: 300 * widget.scale,
                height: 150 * widget.scale,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) {
                  return Icon(
                    Icons.arrow_upward,
                    size: 150 * widget.scale,
                    color: const Color(0xFFFF9800), // 주황색
                  );
                },
              ),
            ),
          );
        },
      );
    } else {
      return Image.asset(
        'assets/images/up.png',
        width: 300 * widget.scale,
        height: 150 * widget.scale,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) {
          return Icon(
            Icons.arrow_upward,
            size: 150 * widget.scale,
            color: const Color(0xFF000000), // 검은색
          );
        },
      );
    }
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _blinkController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 슬롯 개수 (예: 6개)
    const int slotCount = 6;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 40 * widget.scale, // 조리 영역 좌우 마진 확대
        vertical: 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 조리 레이블과 화살표 (같은 행)
          Row(
            children: [
              Image.asset(
                'assets/images/조리.png',
                width: 70 * widget.scale, // 80 * 0.87
                height: 70 * widget.scale, // 80 * 0.87
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) {
                  return Container(
                    width: 80 * widget.scale,
                    height: 80 * widget.scale,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF5D44C),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFF000000), width: 1),
                    ),
                    child: Center(
                      child: Text(
                        '3',
                        style: TextStyle(
                          fontSize: 12 * widget.scale, // 14 * 0.87
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF000000),
                        ),
                      ),
                    ),
                  );
                },
              ),
              SizedBox(width: 9 * widget.scale), // 10 * 0.87
              Text(
                '조리',
                style: TextStyle(
                  fontSize: 50 * widget.scale, // 투입/완료와 동일
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                ),
              ),
              // 바스켓 위치에 맞춰 화살표 배치
              Expanded(
                child: Row(
                  children: List.generate(
                    slotCount,
                    (index) => Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: index < slotCount - 1 ? 20 * widget.scale : 0,
                        ),
                        child: index == 0 // 1번 바스켓 (index 0)의 오른쪽 끝에 down.png 배치
                            ? Align(
                                alignment: Alignment.centerRight,
                                child: (widget.isPreFryComplete && widget.isDialogOpen)
                                    ? AnimatedBuilder(
                                        animation: _blinkController,
                                        builder: (context, child) {
                                          // 팝업이 열려있을 때만 깜빡거림
                                          final shouldBlink = widget.isDialogOpen && _isBlinking;
                                          final opacity = shouldBlink ? _blinkController.value : 1.0;
                                          return Opacity(
                                            opacity: opacity,
                                            child: ColorFiltered(
                                              // 초벌 완료 + 팝업이 떴을 때만 주황색으로 변경
                                              colorFilter: const ColorFilter.mode(
                                                Color(0xFFFF9800), // 주황색
                                                BlendMode.srcIn,
                                              ),
                                              child: Image.asset(
                                                'assets/images/down.png',
                                                width: 300 * widget.scale,
                                                height: 150 * widget.scale,
                                                fit: BoxFit.contain,
                                                errorBuilder: (context, error, stackTrace) {
                                                  return Icon(
                                                    Icons.arrow_downward,
                                                    size: 150 * widget.scale,
                                                    color: const Color(0xFFFF9800), // 주황색
                                                  );
                                                },
                                              ),
                                            ),
                                          );
                                        },
                                      )
                                    : Image.asset(
                                        'assets/images/down.png',
                                        width: 300 * widget.scale,
                                        height: 150 * widget.scale,
                                        fit: BoxFit.contain,
                                        errorBuilder: (context, error, stackTrace) {
                                          return Icon(
                                            Icons.arrow_downward,
                                            size: 150 * widget.scale,
                                            color: const Color(0xFF000000), // 검은색
                                          );
                                        },
                                      ),
                              )
                            : index == 1 // 2번 바스켓 (index 1) - 빈 공간
                                ? SizedBox(height: 150 * widget.scale)
                            : index == 4 // 5번 바스켓 (index 4)의 오른쪽 끝에 up.png 배치
                                ? Align(
                                    alignment: Alignment.centerRight,
                                    child: _buildUpArrow(),
                                  )
                                : SizedBox(height: 150 * widget.scale), // 다른 바스켓은 공간만 확보
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          // 간격 최소화 (거의 붙게)
          // 슬롯 그리드 (각 바스켓과 버튼들)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(
              slotCount,
              (index) => Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: index < slotCount - 1 ? 20 * widget.scale : 0,
                  ),
                  child: Column(
                    children: [
                      // 바스켓 카드
                      GestureDetector(
                        onTap: widget.onCardTap != null
                            ? () => widget.onCardTap!(index)
                            : null,
                        child: SlotCard(
                          slotNumber: index,
                          scale: widget.scale,
                          basketState: widget.basketStates[index],
                          // 이동 중일 때는 깜빡거리지 않음 (모든 이동 관련 깜빡거림 제거)
                          shouldBlink: false,
                          isPreFryComplete: widget.isPreFryComplete,
                          isDialogOpen: widget.isDialogOpen,
                        ),
                      ),
                      SizedBox(height: 12 * widget.scale),
                      // 각 바스켓 아래 버튼들 (세로로)
                      _buildBasketButtons(index, widget.scale),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
  
  Widget _buildBasketButtons(int basketIndex, double scale) {
    final tcpService = TcpService.instance;
    final basket = widget.basketStates[basketIndex];
    
    // 조리 진행률 80% 이상인지 확인
    final bool isCookingPast80 = basket.selectedMenu != null &&
        basket.isCooking &&
        basket.selectedMenu!.cookTime > 0 &&
        (basket.cookRemainingTime <= basket.selectedMenu!.cookTime * 0.2);
    // 오버쿡 상태면 이미 100% 넘었으므로 활성화
    final bool isButtonEnabled = basket.selectedMenu != null &&
        (isCookingPast80 || basket.isOvercooking);

    return Column(
      children: [
        // 오버쿡 / 즉시 완료 버튼 (조리 80% 이상일 때만 활성화)
        Container(
          width: double.infinity,
          height: 85 * scale, // 세로 높이 더 크게
          decoration: BoxDecoration(
            color: isButtonEnabled ? const Color(0xFFE5E5E5) : const Color(0xFFF5F5F5),
            borderRadius: BorderRadius.circular(26 * scale), // 30 * 0.87
            border: Border.all(
              color: isButtonEnabled ? const Color(0xFF000000) : const Color(0xFFBDBDBD),
              width: 1,
            ),
          ),
          child: Material(
            color: const Color(0x00000000),
            child: InkWell(
              onTap: !isButtonEnabled ? null : () {
                // 이미 꺼내기 중이면 동작하지 않음
                if (basket.isOutputting || tcpService.isBasketOutputting(basketIndex)) {
                  return;
                }
                
                final timestamp = DateTime.now().toString().substring(11, 19);
                final basketNumber = basketIndex + 1;
                
                // 즉시완료 버튼 클릭 시:
                // 조리준수 모드: OUTPUT (E_ 없음)
                // AI 모드: E_OUTPUT
                final String outputCommand;
                if (ConfigService.isRecipeMode()) {
                  // 조리준수 모드: E_ 없이 OUTPUT만 사용
                  outputCommand = 'OUTPUT_$basketIndex';
                } else {
                  // AI 모드: E_OUTPUT
                  outputCommand = 'E_OUTPUT_$basketIndex';
                }
                
                // 큐에 이미 같은 명령어가 있는지 확인
                final queueCommands = tcpService.queueCommands;
                final alreadyInQueue = queueCommands.contains(outputCommand) ||
                    queueCommands.contains('OUTPUT_$basketIndex') ||
                    queueCommands.contains('E_OUTPUT_$basketIndex');
                
                if (!alreadyInQueue) {
                  // 기존 OUTPUT 명령어 제거
                  tcpService.removeOutputCommand(basketIndex);
                  // SHAKE, SHAPING 명령어 제거
                  tcpService.removeShakeCommand(basketIndex);
                  tcpService.removeShapingCommand(basketIndex);
                  
                  final operatingMode = ConfigService.getOperatingMode();
                  debugPrint('[$timestamp] 🚨 [수동] 오버쿡 / 즉시 완료 버튼 클릭');
                  debugPrint('  - 바스켓 번호: $basketNumber');
                  debugPrint('  - 메뉴: ${basket.selectedMenu?.name}');
                  debugPrint('  - 운영 모드: $operatingMode');
                  debugPrint('  - 선택된 명령어: $outputCommand');
                  
                  // 명령어를 큐에 추가
                  if (ConfigService.isRecipeMode()) {
                    tcpService.sendMessage(outputCommand);
                  } else {
                    tcpService.sendEmergencyMessage(outputCommand);
                  }
                  // 꺼내기 대기 상태 표시
                  widget.onOutputQueued?.call(basketIndex);
                } else {
                  debugPrint('[$timestamp] ⚠️  이미 큐에 명령어가 있음: $outputCommand');
                }
              },
              borderRadius: BorderRadius.circular(26 * scale), // 30 * 0.87
              child: Center(
                child: Text(
                  '오버쿡 / 즉시 완료',
                  style: TextStyle(
                    fontSize: 28 * scale, // 글씨 크기 줄임
                    fontWeight: FontWeight.bold,
                    color: isButtonEnabled ? const Color(0xFF000000) : const Color(0xFFBDBDBD),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

}

