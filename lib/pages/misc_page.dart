import 'package:flutter/material.dart';
import '../config/menu_config.dart';
import '../services/config_service.dart';

class MiscPage extends StatefulWidget {
  final double scale;

  const MiscPage({super.key, required this.scale});

  @override
  State<MiscPage> createState() => _MiscPageState();
}

class _MiscPageState extends State<MiscPage> {
  List<MenuConfig> _menus = [];
  List<MenuConfig> _sideMenus = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadMenuConfigs();
  }

  Future<void> _loadMenuConfigs() async {
    final menus = await MenuConfigRepository.getMenus();
    final sideMenus = await ConfigService.loadSideMenuConfig();
    if (mounted) {
      setState(() {
        _menus = menus;
        _sideMenus = sideMenus;
        _isLoading = false;
      });
    }
  }

  String _formatTime(int seconds) {
    final min = seconds ~/ 60;
    final sec = seconds % 60;
    if (min > 0 && sec > 0) return '${min}분 ${sec}초';
    if (min > 0) return '${min}분';
    return '${sec}초';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;

    if (_isLoading) {
      return const Scaffold(
        backgroundColor: Color(0xFFF8F9FA),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8F9FA),
      body: Padding(
        padding: EdgeInsets.symmetric(horizontal: 28 * s, vertical: 12 * s),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── 1행: 우선순위 + 성형 억제 ──
              _sectionTitle('명령어 우선순위 & 성형 억제', s),
              SizedBox(height: 8 * s),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _priorityCard('레시피 준수', const Color(0xFF34A853), true, s)),
                    SizedBox(width: 10 * s),
                    Expanded(child: _priorityCard('AI / 생산량', const Color(0xFFEA4335), false, s)),
                    SizedBox(width: 10 * s),
                    Expanded(child: _suppressionCard(s)),
                  ],
                ),
              ),

              SizedBox(height: 18 * s),

              // ── 2행: 명령어 생성 규칙 + AI 스케줄러 ──
              _sectionTitle('명령어 생성 규칙 & AI 스케줄러', s),
              SizedBox(height: 8 * s),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _recipeRulesCard(s)),
                    SizedBox(width: 10 * s),
                    Expanded(child: _productionRulesCard(s)),
                    SizedBox(width: 10 * s),
                    Expanded(child: _aiSchedulerCard(s)),
                  ],
                ),
              ),

              SizedBox(height: 18 * s),

              // ── 3행: 글로벌 설정 ──
              _sectionTitle('글로벌 설정', s),
              SizedBox(height: 8 * s),
              _globalSettingsCard(s),

              SizedBox(height: 18 * s),

              // ── 4행: 메뉴 조리 시간 ──
              _sectionTitle('메뉴 조리 시간', s),
              SizedBox(height: 8 * s),
              _menuTable(_menus, s),

              if (_sideMenus.isNotEmpty) ...[
                SizedBox(height: 18 * s),
                _sectionTitle('사이드 메뉴', s),
                SizedBox(height: 8 * s),
                _menuTable(_sideMenus, s),
              ],

              SizedBox(height: 16 * s),
            ],
          ),
        ),
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 섹션 타이틀
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _sectionTitle(String text, double s) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 42 * s,
        fontWeight: FontWeight.w700,
        color: const Color(0xFF1A1A1A),
        letterSpacing: -0.5,
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 카드 래퍼
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _card({required Widget child, double? padding, required double s}) {
    return Container(
      padding: EdgeInsets.all((padding ?? 16) * s),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(color: const Color(0xFFDDDDDD), width: 1),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: 0.04),
            blurRadius: 10 * s,
            offset: Offset(0, 2 * s),
          ),
        ],
      ),
      child: child,
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 우선순위 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _priorityCard(String title, Color accent, bool isRecipe, double s) {
    final commands = isRecipe
        ? ['OUTPUT', 'INPUT', 'SHAPING', 'MOVE', 'SHAKE', 'CLEAN']
        : ['E_OUTPUT', 'E_SHAPING_OUTPUT', 'INPUT', 'MOVE', 'OUTPUT', 'SHAPING_OUTPUT', 'SHAPING', 'SHAKE', 'CLEAN'];

    final entries = commands.map((cmd) =>
        MapEntry(cmd, ConfigService.getCommandPriorityForMode(cmd, isRecipe: isRecipe))).toList();
    entries.sort((a, b) => a.value.compareTo(b.value));

    return _card(
      s: s,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader(title, accent, s),
          SizedBox(height: 10 * s),
          ...entries.map((e) => _priorityRow(e.key, e.value, s)),
        ],
      ),
    );
  }

  Widget _cardHeader(String title, Color color, double s) {
    return Row(
      children: [
        Container(
          width: 4 * s,
          height: 28 * s,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2 * s),
          ),
        ),
        SizedBox(width: 10 * s),
        Text(
          title,
          style: TextStyle(
            fontSize: 32 * s,
            fontWeight: FontWeight.w700,
            color: const Color(0xFF1A1A1A),
          ),
        ),
      ],
    );
  }

  Widget _priorityRow(String cmd, int priority, double s) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 3 * s),
      child: Row(
        children: [
          Container(
            width: 34 * s,
            height: 34 * s,
            decoration: BoxDecoration(
              color: const Color(0xFFF0F0F0),
              borderRadius: BorderRadius.circular(6 * s),
            ),
            child: Center(
              child: Text(
                '$priority',
                style: TextStyle(
                  fontSize: 25 * s,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF555555),
                ),
              ),
            ),
          ),
          SizedBox(width: 10 * s),
          Text(
            cmd,
            style: TextStyle(
              fontSize: 27 * s,
              fontWeight: FontWeight.w500,
              color: const Color(0xFF333333),
            ),
          ),
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 레시피 규칙 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _recipeRulesCard(double s) {
    return _card(
      s: s,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader('레시피 준수', const Color(0xFF34A853), s),
          SizedBox(height: 10 * s),
          _rule('조리 완료', 'OUTPUT', '성형 미완료여도 OUTPUT만 생성', s),
          _rule('오버쿡 (1번)', 'E_OUTPUT', '1번 바스켓만 예외 허용', s),
          _rule('오버쿡 (2~6번)', '없음', '명령어 생성하지 않음', s),
          _rule('MOVE', '항상 허용', '진행률 제한 없음', s),
          _rule('성형 트리거', 'SHAPING', '정확한 시간에 실행', s),
          _rule('AI 스케줄러', '비활성', null, s),
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // AI/생산량 규칙 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _productionRulesCard(double s) {
    return _card(
      s: s,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader('AI / 생산량', const Color(0xFFEA4335), s),
          SizedBox(height: 10 * s),
          _rule('조리 완료 (성형O)', 'OUTPUT', null, s),
          _rule('조리 완료 (성형X)', 'SHAPING_OUTPUT', '성형 + 배출 복합', s),
          _rule('오버쿡 (성형O)', 'E_OUTPUT', '긴급 배출', s),
          _rule('오버쿡 (성형X)', 'E_SHAPING_OUTPUT', '긴급 성형 + 배출', s),
          _rule('MOVE (조리 95%+)', '스킵', '1번에서 대기 후 배출', s),
          _rule('성형 트리거', 'SHAPING', '억제/스케줄러 적용', s),
          _rule('AI 스케줄러', '활성', '유휴 시 선행 실행', s),
        ],
      ),
    );
  }

  Widget _rule(String trigger, String result, String? detail, double s) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 3 * s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 220 * s,
            child: Text(
              trigger,
              style: TextStyle(fontSize: 26 * s, color: const Color(0xFF666666)),
            ),
          ),
          Text(
            result,
            style: TextStyle(
              fontSize: 26 * s,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF1A73E8),
            ),
          ),
          if (detail != null) ...[
            SizedBox(width: 6 * s),
            Flexible(
              child: Text(
                detail,
                style: TextStyle(fontSize: 23 * s, color: const Color(0xFFAAAAAA)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 성형 억제 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _suppressionCard(double s) {
    return _card(
      s: s,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader('성형 억제', const Color(0xFFEA4335), s),
          SizedBox(height: 6 * s),
          Text(
            'AI/생산량 모드 전용  ·  최후의 수단',
            style: TextStyle(fontSize: 24 * s, color: const Color(0xFF999999)),
          ),
          SizedBox(height: 10 * s),
          _labelBox('억제 조건 (같은 바스켓)', const Color(0xFFFCE4EC), s, [
            '해당 바스켓이 오버쿡 상태',
            '해당 바스켓이 배출 중',
            '해당 바스켓 조리 완료 (남은 시간 ≤ 0)',
          ]),
          SizedBox(height: 8 * s),
          _labelBox('억제 해제', const Color(0xFFE8F5E9), s, [
            '바스켓이 다시 조리 중 + 성형 필요 시',
            'SHAPING 명령어 재추가',
          ]),
          SizedBox(height: 8 * s),
          Text(
            '레시피 모드에서는 억제 없이 정확한 시간에 실행',
            style: TextStyle(fontSize: 24 * s, color: const Color(0xFF1A73E8), fontStyle: FontStyle.italic),
          ),
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // AI 스케줄러 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _aiSchedulerCard(double s) {
    final enabled = ConfigService.isAiSchedulerEnabled();
    final shapingLookahead = ConfigService.getAiShapingLookaheadSeconds();
    final shakeLookahead = ConfigService.getAiLookaheadSeconds();

    return _card(
      s: s,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardHeader('AI 스케줄러', const Color(0xFF1A73E8), s),
          SizedBox(height: 6 * s),
          Text(
            'AI/생산량 모드 전용  ·  유휴 시간 활용',
            style: TextStyle(fontSize: 24 * s, color: const Color(0xFF999999)),
          ),
          SizedBox(height: 10 * s),
          _kvRow('상태', enabled ? 'ON' : 'OFF', s, valueColor: enabled ? const Color(0xFF34A853) : const Color(0xFFEA4335)),
          _kvRow('성형 선행', '${_formatTime(shapingLookahead)} 전부터', s),
          _kvRow('흔들기 선행', '${_formatTime(shakeLookahead)} 전부터', s),
          SizedBox(height: 10 * s),
          _labelBox('성형 선행 조건', const Color(0xFFE8F0FE), s, [
            '로봇 유휴 (큐 비어있음)',
            '트리거까지 $shapingLookahead초 이내',
            '2분 이내 긴급 바스켓 존재 시',
            '남은 시간 적은 바스켓 우선',
          ]),
          SizedBox(height: 8 * s),
          _labelBox('흔들기 선행 조건', const Color(0xFFFFF8E1), s, [
            '로봇 유휴 (큐 비어있음)',
            '트리거까지 $shakeLookahead초 이내',
            '선행 실행 시 정상 트리거에서 스킵',
          ]),
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 글로벌 설정 카드
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _globalSettingsCard(double s) {
    final threshold = ConfigService.getAiModeBasketThreshold();
    final shakePercent = ConfigService.getGlobalShakeTimePercent();
    final overcookPercent = ConfigService.getGlobalOvercookTimePercent();

    return _card(
      s: s,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _cardHeader('AI 모드 자동 전환', const Color(0xFF7B1FA2), s),
                SizedBox(height: 10 * s),
                _kvRow('바스켓 ≥ $threshold개', '생산량 기능 ON', s),
                _kvRow('바스켓 < $threshold개', '레시피 준수로 동작', s),
                _kvRow('체크 주기', '매 1초', s),
              ],
            ),
          ),
          Container(
            width: 1,
            height: 100 * s,
            color: const Color(0xFFEEEEEE),
          ),
          SizedBox(width: 16 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _cardHeader('조리 파라미터', const Color(0xFFFF6D00), s),
                SizedBox(height: 10 * s),
                _kvRow('흔들기 시간', '총 조리의 ${shakePercent.toStringAsFixed(0)}%', s),
                _kvRow('오버쿡 한계', '총 조리의 ${overcookPercent.toStringAsFixed(0)}%', s),
                _kvRow('AI 바스켓 임계치', '$threshold개', s),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 메뉴 테이블
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _menuTable(List<MenuConfig> menus, double s) {
    return _card(
      padding: 0,
      s: s,
      child: Column(
        children: [
          // 헤더
          Container(
            padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 10 * s),
            decoration: BoxDecoration(
              color: const Color(0xFFF8F9FA),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(14 * s),
                topRight: Radius.circular(14 * s),
              ),
            ),
            child: Row(
              children: [
                SizedBox(width: 300 * s, child: _tableHeader('메뉴명', s)),
                Expanded(child: _tableHeader('초벌', s)),
                Expanded(child: _tableHeader('총 조리', s)),
                Expanded(child: _tableHeader('성형 (남은시간)', s)),
              ],
            ),
          ),
          // 데이터 행
          ...menus.asMap().entries.map((entry) {
            final i = entry.key;
            final menu = entry.value;
            final isEven = i % 2 == 0;
            return Container(
              padding: EdgeInsets.symmetric(horizontal: 16 * s, vertical: 9 * s),
              decoration: BoxDecoration(
                color: isEven ? Colors.white : const Color(0xFFFAFAFA),
                borderRadius: i == menus.length - 1
                    ? BorderRadius.only(
                        bottomLeft: Radius.circular(14 * s),
                        bottomRight: Radius.circular(14 * s),
                      )
                    : null,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 300 * s,
                    child: Text(
                      menu.name,
                      style: TextStyle(
                        fontSize: 27 * s,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF1A1A1A),
                      ),
                    ),
                  ),
                  Expanded(child: _tableCell(menu.preFryTime, s)),
                  Expanded(child: _tableCell(menu.cookTime, s)),
                  Expanded(child: _tableCell(menu.shapeStartRemainingTime, s)),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _tableHeader(String text, double s) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 25 * s,
        fontWeight: FontWeight.w600,
        color: const Color(0xFF888888),
      ),
    );
  }

  Widget _tableCell(int seconds, double s) {
    return Text(
      seconds > 0 ? _formatTime(seconds) : '-',
      style: TextStyle(
        fontSize: 27 * s,
        fontWeight: FontWeight.w500,
        color: seconds > 0 ? const Color(0xFF333333) : const Color(0xFFCCCCCC),
      ),
    );
  }

  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  // 공통 위젯
  // ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Widget _kvRow(String label, String value, double s, {Color? valueColor}) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 2.5 * s),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 26 * s, color: const Color(0xFF888888)),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 26 * s,
              fontWeight: FontWeight.w600,
              color: valueColor ?? const Color(0xFF333333),
            ),
          ),
        ],
      ),
    );
  }

  Widget _labelBox(String title, Color bg, double s, List<String> items) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(10 * s),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8 * s),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 24 * s,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF444444),
            ),
          ),
          SizedBox(height: 4 * s),
          ...items.map((item) => Padding(
            padding: EdgeInsets.only(bottom: 2 * s),
            child: Text(
              '· $item',
              style: TextStyle(fontSize: 24 * s, color: const Color(0xFF555555), height: 1.4),
            ),
          )),
        ],
      ),
    );
  }
}
