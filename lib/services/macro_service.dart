import 'dart:async';
import 'package:flutter/foundation.dart';

/// 매크로 서비스 - 3시간 자동 메뉴 투입 상태 관리
/// HeaderWidget과 HomePage 간 상태 공유를 위한 싱글톤 서비스
class MacroService {
  // 싱글톤 인스턴스
  static final MacroService _instance = MacroService._internal();
  static MacroService get instance => _instance;

  MacroService._internal();

  // 매크로 상태
  bool _isMacroRunning = false;
  DateTime? _macroStartTime;

  // 상태 변경 스트림
  final StreamController<bool> _macroStateController =
      StreamController<bool>.broadcast();
  Stream<bool> get macroStateStream => _macroStateController.stream;

  // 남은 시간 스트림
  final StreamController<Duration> _remainingTimeController =
      StreamController<Duration>.broadcast();
  Stream<Duration> get remainingTimeStream => _remainingTimeController.stream;

  // 매크로 토글 콜백 (HomePage에서 등록)
  VoidCallback? _onToggleMacro;
  VoidCallback? _onToggleTestMacro;
  VoidCallback? _onToggleSequentialMacro;
  VoidCallback? _onToggleMotionDemoMacro;
  void Function(List<String> menuNames, int cycles)? _onToggleCustomMacro;

  bool get isMacroRunning => _isMacroRunning;
  DateTime? get macroStartTime => _macroStartTime;

  // 매크로 총 시간 (분)
  int _durationMinutes = 180;

  void setDuration(int minutes) => _durationMinutes = minutes;

  // 남은 시간 계산
  Duration get remainingTime {
    if (!_isMacroRunning || _macroStartTime == null) {
      return Duration(minutes: _durationMinutes);
    }
    final elapsed = DateTime.now().difference(_macroStartTime!);
    final remaining = Duration(minutes: _durationMinutes) - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  // 매크로 토글 콜백 등록
  void registerToggleCallback(VoidCallback callback) {
    _onToggleMacro = callback;
  }

  void registerTestToggleCallback(VoidCallback callback) {
    _onToggleTestMacro = callback;
  }

  void registerSequentialToggleCallback(VoidCallback callback) {
    _onToggleSequentialMacro = callback;
  }

  void registerMotionDemoToggleCallback(VoidCallback callback) {
    _onToggleMotionDemoMacro = callback;
  }

  void registerCustomToggleCallback(
    void Function(List<String> menuNames, int cycles) callback,
  ) {
    _onToggleCustomMacro = callback;
  }

  // 매크로 토글 콜백 해제
  void unregisterToggleCallback() {
    _onToggleMacro = null;
    _onToggleTestMacro = null;
    _onToggleSequentialMacro = null;
    _onToggleMotionDemoMacro = null;
    _onToggleCustomMacro = null;
  }

  // 매크로 상태 변경 (HomePage에서 호출)
  void setMacroRunning(bool isRunning, {DateTime? startTime}) {
    _isMacroRunning = isRunning;
    _macroStartTime = startTime;
    _macroStateController.add(isRunning);

    if (isRunning) {
      debugPrint('🎯 MacroService: 매크로 상태 → 실행 중');
    } else {
      debugPrint('🎯 MacroService: 매크로 상태 → 중지');
    }
  }

  // 남은 시간 업데이트 (HomePage 타이머에서 호출)
  void updateRemainingTime() {
    if (_isMacroRunning) {
      _remainingTimeController.add(remainingTime);
    }
  }

  // 매크로 토글 (HeaderWidget/SettingsPage에서 호출)
  void toggleMacro() {
    if (_onToggleMacro != null) {
      _onToggleMacro!();
    } else {
      debugPrint('⚠️ MacroService: 토글 콜백이 등록되지 않았습니다.');
    }
  }

  // 30분 매크로 토글 (SettingsPage에서 호출)
  void toggleTestMacro() {
    if (_onToggleTestMacro != null) {
      _onToggleTestMacro!();
    } else {
      debugPrint('⚠️ MacroService: 테스트 매크로 토글 콜백이 등록되지 않았습니다.');
    }
  }

  // 순차 메뉴 매크로 토글 (SettingsPage에서 호출)
  void toggleSequentialMacro() {
    if (_onToggleSequentialMacro != null) {
      _onToggleSequentialMacro!();
    } else {
      debugPrint('⚠️ MacroService: 순차 매크로 토글 콜백이 등록되지 않았습니다.');
    }
  }

  // 시연 모션 매크로 토글 (토출 완료 후 다음 투입)
  void toggleMotionDemoMacro() {
    if (_onToggleMotionDemoMacro != null) {
      _onToggleMotionDemoMacro!();
    } else {
      debugPrint('⚠️ MacroService: 시연 모션 매크로 토글 콜백이 등록되지 않았습니다.');
    }
  }

  // 커스텀 매크로 토글 (SettingsPage에서 호출)
  void toggleCustomMacro(List<String> menuNames, int cycles) {
    if (_onToggleCustomMacro != null) {
      _onToggleCustomMacro!(menuNames, cycles);
    } else {
      debugPrint('⚠️ MacroService: 커스텀 매크로 토글 콜백이 등록되지 않았습니다.');
    }
  }

  // 리소스 해제
  void dispose() {
    _macroStateController.close();
    _remainingTimeController.close();
  }
}
