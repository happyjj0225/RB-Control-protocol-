import '../config/menu_config.dart';

class FryerState {
  MenuConfig? selectedMenu;
  bool isPreFrying; // 초벌 중
  bool isCooking; // 조리 중
  int preFryRemainingTime; // 초벌 남은 시간 (초)
  int cookRemainingTime; // 조리 남은 시간 (초)
  bool isOvercooking; // 오버쿡 중
  int overcookTime; // 오버쿡 시간 (초)
  int preFryElapsedTime; // 초벌 완료 후 경과 시간 (초)
  bool isCompleted; // 조리 완료 (꺼내기 대기 중)

  FryerState({
    this.selectedMenu,
    this.isPreFrying = false,
    this.isCooking = false,
    this.preFryRemainingTime = 0,
    this.cookRemainingTime = 0,
    this.isOvercooking = false,
    this.overcookTime = 0,
    this.preFryElapsedTime = 0,
    this.isCompleted = false,
  });

  FryerState copyWith({
    MenuConfig? selectedMenu,
    bool? isPreFrying,
    bool? isCooking,
    int? preFryRemainingTime,
    int? cookRemainingTime,
    bool? isOvercooking,
    int? overcookTime,
    int? preFryElapsedTime,
    bool? isCompleted,
  }) {
    return FryerState(
      selectedMenu: selectedMenu ?? this.selectedMenu,
      isPreFrying: isPreFrying ?? this.isPreFrying,
      isCooking: isCooking ?? this.isCooking,
      preFryRemainingTime: preFryRemainingTime ?? this.preFryRemainingTime,
      cookRemainingTime: cookRemainingTime ?? this.cookRemainingTime,
      isOvercooking: isOvercooking ?? this.isOvercooking,
      overcookTime: overcookTime ?? this.overcookTime,
      preFryElapsedTime: preFryElapsedTime ?? this.preFryElapsedTime,
      isCompleted: isCompleted ?? this.isCompleted,
    );
  }

  bool get isEmpty => selectedMenu == null;
}

