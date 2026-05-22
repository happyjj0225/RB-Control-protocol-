import '../config/menu_config.dart';

class CompleteTrayState {
  final int trayNumber;
  final MenuConfig? menu;
  final String? sauce;
  final bool isOutputting; // 배출중 상태 (OUTPUT_MOTION_START ~ OUTPUT_END)
  final DateTime? completedTime; // 배출 완료 시간 (OUTPUT_END 시점)
  final bool hasShakingCompleted; // 흔들기 완료 여부
  final bool hasShapingCompleted; // 성형 완료 여부

  CompleteTrayState({
    required this.trayNumber,
    this.menu,
    this.sauce,
    this.isOutputting = false,
    this.completedTime,
    this.hasShakingCompleted = false,
    this.hasShapingCompleted = false,
  });

  bool get isEmpty => menu == null && !isOutputting;

  CompleteTrayState copyWith({
    MenuConfig? menu,
    String? sauce,
    bool? isOutputting,
    DateTime? completedTime,
    bool clearMenu = false,
    bool? hasShakingCompleted,
    bool? hasShapingCompleted,
  }) {
    return CompleteTrayState(
      trayNumber: trayNumber,
      menu: clearMenu ? null : (menu ?? this.menu),
      sauce: clearMenu ? null : (sauce ?? this.sauce),
      isOutputting: isOutputting ?? this.isOutputting,
      completedTime: completedTime ?? this.completedTime,
      hasShakingCompleted: clearMenu ? false : (hasShakingCompleted ?? this.hasShakingCompleted),
      hasShapingCompleted: clearMenu ? false : (hasShapingCompleted ?? this.hasShapingCompleted),
    );
  }
}
