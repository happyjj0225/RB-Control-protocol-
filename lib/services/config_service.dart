import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../config/menu_config.dart';

/// 설정 파일을 로드하는 서비스
class ConfigService {
  static TcpConfigData? _tcpConfig;
  static bool _useRobotMock = false;
  static bool _tcpModeLoaded = false;
  static List<MenuConfig>? _menuConfigs;
  static double? _globalShakeTimePercent;
  static double? _globalOvercookTimePercent;
  static String? _operatingMode; // "recipe", "production", "ai"
  static bool _aiAutoProduction = false; // AI 모드 내부: 바스켓 수에 따른 자동 전환 플래그
  static bool _menuButtonEnabled = false; // 메뉴 버튼(치킨/사이드) 활성화 여부 (기본 비활성화)
  static bool _isMenuConfigLoaded = false; // JSON 로드 완료 여부
  static String _configSource =
      '로드 전'; // 설정 소스: '서버', '로컬 저장', '번들 기본값', '하드코딩 기본값'
  static Map<String, dynamic>? _directCommandConfig;
  static Map<String, dynamic>? _serverCommandConfig; // 6601 서버 명령어
  static Map<String, int>? _commandPriorityRecipe; // 조리준수 모드 우선순위
  static Map<String, int>? _commandPriorityProduction; // AI 모드 우선순위

  // 모니터 인덱스 (0-based, Windows 전용, 기본값 2 = 3번 모니터)
  static int _monitorIndex = 2;

  // AI 스마트 스케줄러 설정 (AI 모드 전용)
  static bool _aiSchedulerEnabled = true;
  static int _aiLookaheadSeconds = 30;
  static int _aiShapingLookaheadSeconds = 120; // 성형 전용 (더 넓은 범위)
  static int _aiConflictWindowSeconds = 30; // 충돌 감지 윈도우 (초)
  static int _aiModeBasketThreshold = 4; // AI 모드 생산량 전환 바스켓 수
  static bool _basket1AlwaysAiMode = true; // 1번 바스켓 사용 시 바스켓 수 상관없이 AI모드

  // 운영 모드 변경 스트림 (헤더 등에서 구독)
  static final StreamController<String> _operatingModeController =
      StreamController<String>.broadcast();
  static Stream<String> get operatingModeStream =>
      _operatingModeController.stream;

  static Future<File> _getTcpModeConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/tcp_mode_config.json');
  }

  static Future<bool> loadRobotMockMode({bool forceReload = false}) async {
    if (!_tcpModeLoaded) {
      _useRobotMock = false;
      _tcpModeLoaded = true;
    }
    return _useRobotMock;
  }

  static bool isRobotMockMode() => _useRobotMock;

  static Future<void> setRobotMockMode(bool enabled) async {
    _useRobotMock = enabled;
    _tcpModeLoaded = true;
    _tcpConfig = null;

    try {
      final file = await _getTcpModeConfigFile();
      if (await file.exists()) {
        await file.delete();
      }
      debugPrint(
        '[ConfigService] TCP mode changed for current session: ${enabled ? "mock" : "real"}',
      );
    } catch (e) {
      debugPrint('[ConfigService] Failed to clear TCP mode config: $e');
    }
  }

  static TcpConfigData _mockTcpConfig() {
    return TcpConfigData(
      robotHost: '127.0.0.1',
      robotPort: 29999,
      robotMotionPort: 30003,
      robotFeedbackPort: 30004,
      serverHost: '127.0.0.1',
      serverPort: 6601,
    );
  }

  /// TCP 설정 로드
  static Future<TcpConfigData> loadTcpConfig({bool forceReload = false}) async {
    if (_tcpConfig != null && !forceReload) {
      debugPrint(
        'Using cached TCP config: ${_tcpConfig!.serverHost}:${_tcpConfig!.serverPort}',
      );
      return _tcpConfig!;
    }

    // 강제 리로드 시 캐시 초기화
    if (forceReload) {
      _tcpConfig = null;
    }

    final useRobotMock = await loadRobotMockMode(forceReload: forceReload);
    if (useRobotMock) {
      _tcpConfig = _mockTcpConfig();
      debugPrint(
        'TCP config loaded from developer mock mode: ${_tcpConfig!.robotHost}:${_tcpConfig!.robotPort}',
      );
      return _tcpConfig!;
    }

    try {
      final String jsonString = await rootBundle.loadString(
        'assets/config/tcp_config.json',
      );
      debugPrint('═══════════════════════════════════════════════════════');
      debugPrint('TCP Config JSON 로드:');
      debugPrint('  JSON 내용: $jsonString');
      debugPrint('═══════════════════════════════════════════════════════');

      final Map<String, dynamic> json = jsonDecode(jsonString);
      debugPrint('JSON 파싱 완료:');
      debugPrint('  robot.host: ${json['robot']?['host']}');
      debugPrint('  server.host: ${json['server']?['host']}');

      _tcpConfig = TcpConfigData.fromJson(json);
      debugPrint('TCP config loaded successfully:');
      debugPrint('  Robot: ${_tcpConfig!.robotHost}:${_tcpConfig!.robotPort}');
      debugPrint(
        '  Server: ${_tcpConfig!.serverHost}:${_tcpConfig!.serverPort}',
      );
      debugPrint('═══════════════════════════════════════════════════════');
      return _tcpConfig!;
    } catch (e) {
      debugPrint('Failed to load TCP config: $e');
      debugPrint(
        'ERROR: TCP config file is required. Please check assets/config/tcp_config.json',
      );
      rethrow; // JSON 파일이 없으면 에러 발생
    }
  }

  /// 전역 쉐이킹 시간 퍼센트 가져오기
  static double getGlobalShakeTimePercent() {
    return _globalShakeTimePercent ??
        35.0; // 기본값 (menu_config.json: shakeTimePercent: 35)
  }

  /// 현재 설정 소스 반환 ('서버', '로컬 저장', '번들 기본값', '하드코딩 기본값')
  static String getConfigSource() => _configSource;

  /// 모니터 인덱스 가져오기 (0-based, 기본값 0 = 1번 모니터)
  static int getMonitorIndex() => _monitorIndex;

  /// 모니터 인덱스 설정 및 로컬 파일에 저장
  static Future<void> setMonitorIndex(int index) async {
    _monitorIndex = index;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/monitor_config.json');
      await file.writeAsString(jsonEncode({'monitorIndex': index}));
      debugPrint('[ConfigService] 모니터 인덱스 저장: ${index + 1}번 모니터');
    } catch (e) {
      debugPrint('[ConfigService] 모니터 인덱스 저장 실패: $e');
    }
  }

  /// 로컬 파일에서 모니터 인덱스 로드 (main.dart에서 앱 시작 시 호출)
  static Future<void> loadMonitorIndex() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/monitor_config.json');
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        _monitorIndex = (json['monitorIndex'] as num?)?.toInt() ?? 0;
        debugPrint('[ConfigService] 모니터 인덱스 로드: ${_monitorIndex + 1}번 모니터');
      }
    } catch (e) {
      debugPrint('[ConfigService] 모니터 인덱스 로드 실패 (기본값 사용): $e');
    }
  }

  /// 전역 쉐이킹 시간 퍼센트 설정
  static void setGlobalShakeTimePercent(double percent) {
    _globalShakeTimePercent = percent;
    // 메뉴 캐시 무효화하여 다시 로드 시 새로운 퍼센트 적용
    _menuConfigs = null;
  }

  /// 전역 오버쿡 시간 퍼센트 설정
  static void setGlobalOvercookTimePercent(double percent) {
    _globalOvercookTimePercent = percent;
  }

  /// 전역 오버쿡 시간 퍼센트 가져오기
  static double getGlobalOvercookTimePercent() {
    return _globalOvercookTimePercent ??
        3.0; // 기본값 (assets/config/menu_config.json)
  }

  /// 운영 모드 가져오기 (기본값: "recipe" 레시피 준수 모드)
  /// "recipe": 레시피 준수 모드, "production": 생산량 모드, "ai": AI 모드 (자동 전환)
  static String getOperatingMode() {
    return _operatingMode ?? 'recipe';
  }

  /// 운영 모드 설정 ("recipe", "production", "ai")
  static void setOperatingMode(String mode) {
    _operatingMode = mode;
    if (!_operatingModeController.isClosed) {
      _operatingModeController.add(mode);
    }
    final modeName = switch (mode) {
      'production' => '생산량 모드',
      'ai' => 'AI 모드',
      _ => '레시피 준수 모드',
    };
    debugPrint('[ConfigService] 운영 모드 변경: $mode ($modeName)');
  }

  /// 메뉴 버튼 활성화 여부
  static bool isMenuButtonEnabled() => _menuButtonEnabled;
  static void setMenuButtonEnabled(bool value) {
    _menuButtonEnabled = value;
    debugPrint('[ConfigService] 메뉴 버튼 ${value ? "활성화" : "비활성화"}');
  }

  /// 운영 모드 순환 (레시피 → 생산량 → AI → 레시피)
  static void cycleOperatingMode() {
    final current = getOperatingMode();
    final newMode = switch (current) {
      'recipe' => 'production',
      'production' => 'ai',
      _ => 'recipe',
    };
    setOperatingMode(newMode);
  }

  /// 생산량 기능 활성화 여부
  /// - 생산량 모드: 항상 true
  /// - AI 모드: 바스켓 3개 이상이면 true, 아니면 false
  /// - 레시피 준수 모드: 항상 false
  static bool isProductionMode() {
    final mode = _operatingMode ?? 'recipe';
    if (mode == 'production') return true;
    if (mode == 'ai') return _aiAutoProduction;
    return false; // recipe
  }

  /// 레시피 준수 모드인지 확인
  static bool isRecipeMode() {
    return (_operatingMode ?? 'recipe') == 'recipe';
  }

  /// AI 모드인지 확인 (바스켓 수에 따라 자동 전환)
  static bool isAiMode() {
    return (_operatingMode ?? 'recipe') == 'ai';
  }

  /// AI 모드 내부 자동 생산량 플래그 설정 (home_page 타이머에서 호출)
  static void setAiAutoProduction(bool value) {
    _aiAutoProduction = value;
  }

  /// AI 스마트 스케줄러 활성화 여부
  static bool isAiSchedulerEnabled() => _aiSchedulerEnabled;

  /// AI 스케줄러 Lookahead 시간 (초) - 흔들기용
  static int getAiLookaheadSeconds() => _aiLookaheadSeconds;

  /// AI 스케줄러 성형 전용 Lookahead 시간 (초) - 성형은 더 넓은 범위로 미리 실행
  static int getAiShapingLookaheadSeconds() => _aiShapingLookaheadSeconds;

  /// AI 스케줄러 충돌 감지 윈도우 (초) - 이 범위 내에 다른 명령이 있으면 충돌로 판단하여 선행 실행
  static int getAiConflictWindowSeconds() => _aiConflictWindowSeconds;

  /// AI 모드 생산량 전환 바스켓 수 (이 수 이상이면 생산량 기능 활성화)
  static int getAiModeBasketThreshold() => _aiModeBasketThreshold;

  /// 1번 바스켓 사용 시 바스켓 수 상관없이 AI모드(생산량) 전환
  static bool isBasket1AlwaysAiMode() => _basket1AlwaysAiMode;

  /// 특정 모드의 명령어 우선순위 가져오기 (정보 페이지 등에서 사용)
  /// isRecipe: true = 레시피 모드, false = AI/생산량 모드
  static int getCommandPriorityForMode(
    String commandType, {
    required bool isRecipe,
  }) {
    final upper = commandType.toUpperCase();
    if (isRecipe) {
      if (_commandPriorityRecipe != null &&
          _commandPriorityRecipe!.containsKey(upper)) {
        return _commandPriorityRecipe![upper]!;
      }
      const recipeDefaults = {
        'OUTPUT': 0,
        'INPUT': 1,
        'MOVE': 2,
        'SHAPING': 3,
        'SHAKE': 4,
        'CLEAN': 4,
      };
      return recipeDefaults[upper] ?? 99;
    } else {
      if (_commandPriorityProduction != null &&
          _commandPriorityProduction!.containsKey(upper)) {
        return _commandPriorityProduction![upper]!;
      }
      const productionDefaults = {
        'E_OUTPUT': 0,
        'E_SHAPING_OUTPUT': 0,
        'INPUT': 1,
        'MOVE': 2,
        'OUTPUT': 3,
        'SHAPING_OUTPUT': 3,
        'SHAPING': 4,
        'SHAKE': 5,
        'CLEAN': 5,
      };
      return productionDefaults[upper] ?? 99;
    }
  }

  /// 명령어 우선순위 가져오기 (숫자가 작을수록 높은 우선순위)
  /// 현재 운영 모드에 따라 다른 우선순위 반환
  /// 조리준수 기본값: OUTPUT(0) > INPUT(1) > SHAPING(2) > MOVE(3) > SHAKE/CLEAN(4)
  /// AI 모드 기본값: E_OUTPUT(0) > OUTPUT(1) > INPUT(2) > SHAPING(3) > MOVE(4) > SHAKE/CLEAN(5)
  static int getCommandPriority(String commandType) {
    final upper = commandType.toUpperCase();

    if (isRecipeMode()) {
      if (_commandPriorityRecipe != null &&
          _commandPriorityRecipe!.containsKey(upper)) {
        return _commandPriorityRecipe![upper]!;
      }
      const recipeDefaults = {
        'OUTPUT': 0,
        'INPUT': 1,
        'MOVE': 2,
        'SHAPING': 3,
        'SHAKE': 4,
        'CLEAN': 4,
      };
      return recipeDefaults[upper] ?? 99;
    } else {
      if (_commandPriorityProduction != null &&
          _commandPriorityProduction!.containsKey(upper)) {
        return _commandPriorityProduction![upper]!;
      }
      const productionDefaults = {
        'E_OUTPUT': 0,
        'E_SHAPING_OUTPUT': 0,
        'INPUT': 1,
        'MOVE': 2,
        'OUTPUT': 3,
        'SHAPING_OUTPUT': 3,
        'SHAPING': 4,
        'SHAKE': 5,
        'CLEAN': 5,
      };
      return productionDefaults[upper] ?? 99;
    }
  }

  /// 메뉴 설정 로드
  /// 우선순위: 인메모리 캐시 → 로컬 저장 파일(서버에서 받은 것) → 번들 asset → 하드코딩 기본값
  static Future<List<MenuConfig>> loadMenuConfig({
    bool forceReload = false,
  }) async {
    if (forceReload) {
      _menuConfigs = null;
    }
    if (_menuConfigs != null) {
      return _menuConfigs!;
    }

    // 항상 번들 asset 사용 (서버 설정 무시)
    try {
      final String jsonString = await rootBundle.loadString(
        'assets/config/menu_config.json',
      );
      final Map<String, dynamic> json = jsonDecode(jsonString);
      _applyConfigJson(json, source: 'asset');
      await _mergeCustomMenuConfigs();
      return _menuConfigs!;
    } catch (e) {
      debugPrint('[ConfigService] Failed to load asset menu config: $e');
    }

    // 3) 하드코딩 기본값
    _configSource = '하드코딩 기본값';
    _globalShakeTimePercent = 35.0;
    _globalOvercookTimePercent = 3.0;
    _operatingMode ??= 'recipe';
    _isMenuConfigLoaded = true;
    _menuConfigs = [
      MenuConfig(
        name: '테스트 메뉴',
        preFryTime: 5,
        cookTime: 20,
        shapeStartRemainingTime: 0,
      ),
    ];
    return _menuConfigs!;
  }

  static List<MenuConfig> _parseMenuConfigMap(Map<String, dynamic> menuMap) {
    final result = <MenuConfig>[];
    for (final entry in menuMap.entries) {
      try {
        final times = (entry.value as String)
            .split(',')
            .map((x) => int.parse(x.trim()))
            .toList();
        if (times.length >= 3) {
          final name = entry.key.split('+').first.trim();
          result.add(
            MenuConfig(
              name: name.isEmpty ? entry.key : name,
              preFryTime: times[0],
              cookTime: times[1],
              shapeStartRemainingTime: times[2],
            ),
          );
        }
      } catch (e) {
        debugPrint(
          '[ConfigService] menuConfig parse error for ${entry.key}: $e',
        );
      }
    }
    return result;
  }

  static Future<File> _getCustomMenuConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/custom_menu_config.json');
  }

  static Future<Map<String, dynamic>> _loadCustomMenuConfigJson() async {
    try {
      final file = await _getCustomMenuConfigFile();
      File? sourceFile = file;

      if (!await sourceFile.exists()) {
        final documentsFile = File(
          '${Platform.environment['USERPROFILE']}\\Documents\\custom_menu_config.json',
        );
        sourceFile = await documentsFile.exists() ? documentsFile : null;
      }

      if (sourceFile == null) {
        return {'menuConfig': <String, String>{}};
      }

      final json = jsonDecode(await sourceFile.readAsString());
      if (json is Map<String, dynamic>) {
        json['menuConfig'] ??= <String, String>{};
        return json;
      }
    } catch (e) {
      debugPrint('[ConfigService] Failed to load custom menu config: $e');
    }
    return {'menuConfig': <String, String>{}};
  }

  static Future<List<MenuConfig>> loadCustomMenuConfigs() async {
    final json = await _loadCustomMenuConfigJson();
    final menuMap = json['menuConfig'];
    if (menuMap is Map<String, dynamic>) {
      return _parseMenuConfigMap(menuMap);
    }
    return [];
  }

  static Future<void> _mergeCustomMenuConfigs() async {
    if (_menuConfigs == null) return;

    final customMenus = await loadCustomMenuConfigs();
    if (customMenus.isEmpty) return;

    final merged = <String, MenuConfig>{
      for (final menu in _menuConfigs!) menu.name: menu,
    };
    for (final menu in customMenus) {
      merged[menu.name] = menu;
    }
    _menuConfigs = merged.values.toList();
  }

  static Future<void> addCustomMenuConfig(MenuConfig menu) async {
    final json = await _loadCustomMenuConfigJson();
    final menuMap = Map<String, dynamic>.from(
      json['menuConfig'] as Map? ?? <String, dynamic>{},
    );

    final key = menu.name.replaceAll(' + ', '+');
    menuMap[key] =
        '${menu.preFryTime},${menu.cookTime},${menu.shapeStartRemainingTime}';

    json['menuConfig'] = menuMap;

    final file = await _getCustomMenuConfigFile();
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(json));

    _menuConfigs = null;
    MenuConfigRepository.clearCache();
    debugPrint('[ConfigService] Custom menu saved: ${menu.name}');
  }

  /// Internal: parse a full config JSON and apply to in-memory state.
  /// Used by both local JSON loading and applyRemoteConfig.
  static void _applyConfigJson(
    Map<String, dynamic> json, {
    String source = 'remote',
  }) {
    // 설정 소스 추적
    _configSource = switch (source) {
      'server' || 'remote' => '서버',
      'local-saved' => '로컬 저장',
      'asset' => '번들 기본값',
      _ => source,
    };
    // globalSettings
    if (json.containsKey('globalSettings')) {
      final gs = json['globalSettings'] as Map<String, dynamic>;
      _globalShakeTimePercent =
          (gs['shakeTimePercent'] as num?)?.toDouble() ?? 35.0;
      final overcookVal =
          (gs['overcookTimePercent'] ?? gs['overcookPercent']) as num?;
      _globalOvercookTimePercent = overcookVal?.toDouble() ?? 3.0;
    } else {
      _globalShakeTimePercent ??= 35.0;
      _globalOvercookTimePercent ??= 3.0;
    }

    // Operating mode: local-only (never overwritten by server)
    _operatingMode ??= 'recipe';
    if (!_operatingModeController.isClosed) {
      _operatingModeController.add(_operatingMode!);
    }

    // aiScheduler
    if (json.containsKey('aiScheduler')) {
      final ai = json['aiScheduler'] as Map<String, dynamic>;
      _aiSchedulerEnabled = ai['enabled'] as bool? ?? true;
      _aiLookaheadSeconds = (ai['lookaheadSeconds'] as num?)?.toInt() ?? 30;
      _aiShapingLookaheadSeconds =
          (ai['shapingLookaheadSeconds'] as num?)?.toInt() ?? 120;
      _aiConflictWindowSeconds =
          (ai['conflictWindowSeconds'] as num?)?.toInt() ?? 30;
      _aiModeBasketThreshold =
          (ai['aiModeBasketThreshold'] as num?)?.toInt() ?? 4;
      _basket1AlwaysAiMode = ai['basket1AlwaysAiMode'] as bool? ?? true;
    }

    // commandPriority — 서버에서 덮어씌우지 않음 (코드 기본값 사용)
    // 서버 config에 commandPriority가 있어도 무시
    if (false && json.containsKey('commandPriority')) {
      final cp = json['commandPriority'] as Map<String, dynamic>;
      if (cp.containsKey('recipe')) {
        _commandPriorityRecipe = {};
        for (final e in (cp['recipe'] as Map<String, dynamic>).entries) {
          if (e.value is num) {
            _commandPriorityRecipe![e.key.toUpperCase()] = (e.value as num)
                .toInt();
          }
        }
      }
      if (cp.containsKey('production')) {
        _commandPriorityProduction = {};
        for (final e in (cp['production'] as Map<String, dynamic>).entries) {
          if (e.value is num) {
            _commandPriorityProduction![e.key.toUpperCase()] = (e.value as num)
                .toInt();
          }
        }
      }
    }

    // menuConfig
    if (json.containsKey('menuConfig')) {
      final menuMap = json['menuConfig'] as Map<String, dynamic>;
      _menuConfigs = _parseMenuConfigMap(menuMap);
    }

    // sideConfig
    if (json.containsKey('sideConfig')) {
      _sideMenuConfigs = _parseSideConfig(
        json['sideConfig'] as Map<String, dynamic>,
      );
    }

    _isMenuConfigLoaded = true;
    debugPrint(
      '[ConfigService] Config applied ($source): shake=${_globalShakeTimePercent}%, overcook=${_globalOvercookTimePercent}%, menus=${_menuConfigs?.length ?? 0}',
    );
  }

  // Side menu cache (populated by applyRemoteConfig or loadSideMenuConfig)
  static List<MenuConfig>? _sideMenuConfigs;

  /// 사이드 메뉴 설정 로드
  /// 우선순위: 인메모리 캐시 → 로컬 저장 파일 → 번들 asset → 하드코딩 기본값
  static Future<List<MenuConfig>> loadSideMenuConfig() async {
    if (_sideMenuConfigs != null) return _sideMenuConfigs!;

    // 1) 로컬 저장 파일 (서버에서 받아 저장한 최신 설정)
    final localConfig = await _loadConfigFromLocal();
    if (localConfig != null && localConfig.containsKey('sideConfig')) {
      _sideMenuConfigs = _parseSideConfig(
        localConfig['sideConfig'] as Map<String, dynamic>,
      );
      if (_sideMenuConfigs!.isNotEmpty) return _sideMenuConfigs!;
    }

    // 2) 번들 asset
    try {
      final String jsonString = await rootBundle.loadString(
        'assets/config/menu_config.json',
      );
      final Map<String, dynamic> json = jsonDecode(jsonString);
      _sideMenuConfigs = _parseSideConfig(
        json['sideConfig'] as Map<String, dynamic>? ?? {},
      );
      return _sideMenuConfigs!;
    } catch (e) {
      debugPrint('[ConfigService] Failed to load side menu config: $e');
    }

    // 3) 하드코딩 기본값
    return [
      MenuConfig(
        name: '치즈볼',
        preFryTime: 0,
        cookTime: 180,
        shapeStartRemainingTime: 0,
      ),
    ];
  }

  static List<MenuConfig> _parseSideConfig(Map<String, dynamic> sideMap) {
    final result = <MenuConfig>[];
    for (final entry in sideMap.entries) {
      try {
        final times = (entry.value as String)
            .split(',')
            .map((x) => int.parse(x.trim()))
            .toList();
        if (times.length >= 3) {
          result.add(
            MenuConfig(
              name: entry.key,
              preFryTime: times[0],
              cookTime: times[1],
              shapeStartRemainingTime: times[2],
            ),
          );
        }
      } catch (e) {
        debugPrint(
          '[ConfigService] Side menu parse error for ${entry.key}: $e',
        );
      }
    }
    return result;
  }

  /// 로봇 직접 명령어 설정 로드
  static Future<Map<String, dynamic>> loadDirectCommandConfig() async {
    if (_directCommandConfig != null) {
      return _directCommandConfig!;
    }

    try {
      final String jsonString = await rootBundle.loadString(
        'assets/config/direct_command.json',
      );
      final Map<String, dynamic> json = jsonDecode(jsonString);
      _directCommandConfig = json;
      debugPrint('Direct command config loaded successfully');
      return _directCommandConfig!;
    } catch (e) {
      debugPrint('Failed to load direct command config: $e');
      debugPrint('Using default direct command values');
      // 기본값 반환
      _directCommandConfig = {
        'GRIPPER': {
          'idle_1': 'ToolDO(1, 1)',
          'idle_2': 'ToolDO(2, 1)',
          'open_1': 'ToolDO(1, 0)',
          'open_2': 'ToolDO(2, 1)',
          'close_1': 'ToolDO(1, 1)',
          'close_2': 'ToolDO(2, 0)',
        },
        'PAUSE': {'pause': 'Pause()', 'continue': 'Continue()'},
        'SCRIPT': {'run': 'RunScript(blockly_1217)', 'stop': 'Stop()'},
        'MOVEMENT': {
          'home_pose':
              'MovJ(pose={-588.6979,155.05,356.7236,-175.6931,-1.4413,165.5511}, user=0, tool=1, a=20, v=50)',
          'clean_pose':
              'MovJ(pose={-588.6979,155.05,356.7236,-175.6931,-1.4413,165.5511}, user=0, tool=1, a=20, v=50)',
        },
        'ERROR': {'clear': 'ClearError()'},
        'ROBOT_CONTROL': {
          'enable': 'EnableRobot(0.5)',
          'disable': 'DisableRobot()',
          'request_control': 'RequestControl()',
          'tcp_on': 'RequestControl()',
        },
        'DIRECT_TEACH': {'start': 'StartDrag()', 'stop': 'StopDrag()'},
        'EMERGENCY': {
          'stop': 'EmergencyStop(1)',
          'release': 'EmergencyStop(0)',
        },
      };
      return _directCommandConfig!;
    }
  }

  /// 로봇 명령어 가져오기 (예: 'ROBOT_CONTROL', 'enable')
  static Future<String> getRobotCommand(String category, String command) async {
    final config = await loadDirectCommandConfig();
    try {
      return config[category]?[command] as String? ?? '';
    } catch (e) {
      debugPrint('Failed to get robot command: $category.$command - $e');
      return '';
    }
  }

  /// 6601 서버 명령어 설정 로드
  static Future<Map<String, dynamic>> loadServerCommandConfig() async {
    if (_serverCommandConfig != null) {
      return _serverCommandConfig!;
    }

    try {
      final String jsonString = await rootBundle.loadString(
        'assets/config/server_command.json',
      );
      final Map<String, dynamic> json = jsonDecode(jsonString);
      _serverCommandConfig = json;
      debugPrint('Server command config loaded successfully');
      return _serverCommandConfig!;
    } catch (e) {
      debugPrint('Failed to load server command config: $e');
      debugPrint('Using default server command values');
      // 기본값 반환
      _serverCommandConfig = {
        'SCRIPT': {'get_status': 'GET_SCRIPT_STATUS', 'stop': 'Stop()'},
        'RESPONSE': {'script_on': 'SCRIPT_ON'},
      };
      return _serverCommandConfig!;
    }
  }

  /// 6601 서버 명령어 가져오기 (예: 'SCRIPT', 'stop')
  static Future<String> getServerCommand(
    String category,
    String command,
  ) async {
    final config = await loadServerCommandConfig();
    try {
      return config[category]?[command] as String? ?? '';
    } catch (e) {
      debugPrint('Failed to get server command: $category.$command - $e');
      return '';
    }
  }

  /// Bridge 서버에서 받은 설정 무시 (항상 번들 asset만 사용)
  static void applyRemoteConfig(Map<String, dynamic> json) {
    debugPrint('[ConfigService] 서버 설정 무시 — 번들 asset만 사용');
  }

  /// 로컬 파일 경로 (앱 문서 디렉터리)
  static Future<File> _getLocalConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/menu_config.json');
  }

  /// 서버에서 받은 설정을 로컬 파일에 저장
  static Future<void> _saveConfigToLocal(Map<String, dynamic> json) async {
    try {
      final file = await _getLocalConfigFile();
      await file.writeAsString(jsonEncode(json));
      debugPrint('[ConfigService] Server config saved to local: ${file.path}');
    } catch (e) {
      debugPrint('[ConfigService] Failed to save config to local: $e');
    }
  }

  /// 로컬 저장 파일에서 설정 로드 (서버에서 받아 저장한 것)
  static Future<Map<String, dynamic>?> _loadConfigFromLocal() async {
    try {
      final file = await _getLocalConfigFile();
      if (await file.exists()) {
        final jsonString = await file.readAsString();
        return jsonDecode(jsonString) as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('[ConfigService] Failed to load local config file: $e');
    }
    return null;
  }

  /// 현재 인메모리 설정을 JSON Map으로 직렬화 (서버 저장용)
  /// operatingMode는 포함하지 않음 (K1 로컬)
  static Map<String, dynamic> exportConfig() {
    // menuConfig 재구성: MenuConfig 리스트 → "이름": "초벌,조리,성형" 맵
    final menuMap = <String, String>{};
    if (_menuConfigs != null) {
      for (final m in _menuConfigs!) {
        final key = m.name.replaceAll(' + ', '+');
        menuMap[key] =
            '${m.preFryTime},${m.cookTime},${m.shapeStartRemainingTime}';
      }
    }

    return {
      'globalSettings': {
        'shakeTimePercent': _globalShakeTimePercent ?? 35.0,
        'overcookTimePercent': _globalOvercookTimePercent ?? 3.0,
      },
      'commandPriority': {
        'recipe':
            _commandPriorityRecipe ??
            {
              'OUTPUT': 0,
              'INPUT': 1,
              'MOVE': 2,
              'SHAPING': 3,
              'SHAKE': 4,
              'CLEAN': 4,
            },
        'production':
            _commandPriorityProduction ??
            {
              'E_OUTPUT': 0,
              'E_SHAPING_OUTPUT': 0,
              'INPUT': 1,
              'MOVE': 2,
              'OUTPUT': 3,
              'SHAPING_OUTPUT': 3,
              'SHAPING': 4,
              'SHAKE': 5,
              'CLEAN': 5,
            },
      },
      'aiScheduler': {
        'enabled': _aiSchedulerEnabled,
        'lookaheadSeconds': _aiLookaheadSeconds,
        'shapingLookaheadSeconds': _aiShapingLookaheadSeconds,
        'conflictWindowSeconds': _aiConflictWindowSeconds,
        'aiModeBasketThreshold': _aiModeBasketThreshold,
        'basket1AlwaysAiMode': _basket1AlwaysAiMode,
      },
      'menuConfig': menuMap,
    };
  }

  /// 설정 캐시 초기화 (앱 재시작 시)
  static void clearCache() {
    _tcpConfig = null;
    _menuConfigs = null;
    _globalShakeTimePercent = null;
    _globalOvercookTimePercent = null;
    _operatingMode = null;
    _aiAutoProduction = false;
    _isMenuConfigLoaded = false; // JSON 로드 플래그도 초기화
    _sideMenuConfigs = null;
    _directCommandConfig = null;
    _serverCommandConfig = null;
    _commandPriorityRecipe = null;
    _commandPriorityProduction = null;
    _aiSchedulerEnabled = true;
    _aiLookaheadSeconds = 30;
    _aiShapingLookaheadSeconds = 120;
    _aiConflictWindowSeconds = 30;
    _aiModeBasketThreshold = 4;
    _basket1AlwaysAiMode = true;
  }
}

/// TCP 설정 데이터 클래스
class TcpConfigData {
  final String robotHost;
  final int robotPort;
  final int robotMotionPort;
  final int robotFeedbackPort;
  final String serverHost;
  final int serverPort;

  TcpConfigData({
    required this.robotHost,
    required this.robotPort,
    required this.robotMotionPort,
    required this.robotFeedbackPort,
    required this.serverHost,
    required this.serverPort,
  });

  factory TcpConfigData.fromJson(Map<String, dynamic> json) {
    // 모든 IP 주소는 tcp_config.json에서 관리
    final robotHost = json['robot']?['host'];
    final robotPort = json['robot']?['port'];
    final robotMotionPort = json['robot']?['motionPort'];
    final robotFeedbackPort = json['robot']?['feedbackPort'];
    final serverHost = json['server']?['host'];
    final serverPort = json['server']?['port'];

    if (robotHost == null || serverHost == null) {
      throw Exception(
        'TCP config is incomplete. Please check assets/config/tcp_config.json\n'
        'Required fields: robot.host, server.host',
      );
    }

    return TcpConfigData(
      robotHost: robotHost as String,
      robotPort: robotPort as int? ?? 29999,
      robotMotionPort: robotMotionPort as int? ?? 30003,
      robotFeedbackPort: robotFeedbackPort as int? ?? 30004,
      serverHost: serverHost as String,
      serverPort: serverPort as int? ?? 6601,
    );
  }
}
