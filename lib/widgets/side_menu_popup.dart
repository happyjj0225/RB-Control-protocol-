import 'package:flutter/material.dart';
import '../config/menu_config.dart';
import '../services/config_service.dart';

class SideMenuPopup extends StatefulWidget {
  final double scale;
  final Function(MenuConfig) onMenuSelected;

  const SideMenuPopup({
    super.key,
    required this.scale,
    required this.onMenuSelected,
  });

  @override
  State<SideMenuPopup> createState() => _SideMenuPopupState();
}

class _SideMenuPopupState extends State<SideMenuPopup> {
  MenuConfig? _selectedMenu;
  List<MenuConfig> _sideMenus = [];

  @override
  void initState() {
    super.initState();
    _loadSideMenus();
  }

  Future<void> _loadSideMenus() async {
    // ConfigService에서 사이드 메뉴 로드
    final sideMenus = await ConfigService.loadSideMenuConfig();
    setState(() {
      _sideMenus = sideMenus;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        width: 1914 * widget.scale,
        height: 1305 * widget.scale,
        padding: EdgeInsets.all(40 * widget.scale),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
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
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 제목
            Center(
              child: Text(
                '사이드',
                style: TextStyle(
                  fontSize: 65 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * widget.scale,
                ),
              ),
            ),
            SizedBox(height: 10 * widget.scale),
            // 구분선
            Container(
              height: 2 * widget.scale,
              color: const Color(0xFFE0E0E0),
              margin: EdgeInsets.symmetric(vertical: 10 * widget.scale),
            ),

            // 에러 메시지 (메뉴 미선택 시)
            if (_selectedMenu == null)
              Padding(
                padding: EdgeInsets.only(bottom: 10 * widget.scale),
                child: Text(
                  '메뉴를 선택해주세요',
                  style: TextStyle(
                    fontSize: 32 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFE74C3C),
                  ),
                ),
              ),

            // 사이드 메뉴 선택 (1단 구성)
            _buildMenuSelection(),

            SizedBox(height: 15 * widget.scale),

            // 선택된 메뉴 시간 정보
            _buildMenuTimeInfo(),

            const Spacer(),

            // 취소 + 선택완료 버튼
            Row(
              children: [
                // 취소 버튼
                Expanded(
                  child: _buildCancelButton(),
                ),
                SizedBox(width: 20 * widget.scale),
                // 선택완료 버튼
                Expanded(
                  child: _buildCompleteButton(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuSelection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '메뉴 선택 (1개 필수)',
          style: TextStyle(
            fontSize: 35 * widget.scale, // 40 * 0.87
            fontWeight: FontWeight.bold,
            color: const Color(0xFF333333),
          ),
        ),
        SizedBox(height: 15 * widget.scale),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 20 * widget.scale),
          child: Wrap(
            spacing: 25 * widget.scale,
            runSpacing: 20 * widget.scale,
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: _sideMenus.map((menu) {
              final isSelected = _selectedMenu?.name == menu.name;
              return _buildMenuButton(menu, isSelected);
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildMenuButton(MenuConfig menu, bool isSelected) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          setState(() {
            _selectedMenu = menu;
          });
        },
        borderRadius: BorderRadius.circular(30 * widget.scale),
        child: Container(
          width: 335 * widget.scale,
          height: 191 * widget.scale,
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFFFFD700) // 선택됨: 금색
                : const Color(0xFFF5F5F5), // 기본: 회색
            borderRadius: BorderRadius.circular(30 * widget.scale),
            border: Border.all(
              color: isSelected
                  ? const Color(0xFFFFA500) // 선택됨: 주황색 테두리
                  : const Color(0xFF000000), // 기본: 검은색 테두리
              width: 1,
            ),
          ),
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 10 * widget.scale),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  menu.name,
                  style: TextStyle(
                    fontSize: 44 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF333333),
                  ),
                  maxLines: 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatMinSec(int totalSeconds) {
    final min = totalSeconds ~/ 60;
    final sec = totalSeconds % 60;
    if (min > 0 && sec > 0) return '$min분 $sec초';
    if (min > 0) return '$min분';
    return '$sec초';
  }

  Widget _buildMenuTimeInfo() {
    if (_selectedMenu == null) return const SizedBox.shrink();

    final menu = _selectedMenu!;
    final s = widget.scale;

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 20 * s, vertical: 12 * s),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F5F5),
        borderRadius: BorderRadius.circular(15 * s),
        border: Border.all(color: const Color(0xFFDDDDDD), width: 1),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _buildTimeInfoChip(s, '총 조리', _formatMinSec(menu.cookTime), const Color(0xFF2196F3)),
        ],
      ),
    );
  }

  Widget _buildTimeInfoChip(double s, String label, String value, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10 * s,
          height: 10 * s,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
        SizedBox(width: 8 * s),
        Text(
          '$label: ',
          style: TextStyle(fontSize: 35 * s, fontWeight: FontWeight.w500, color: const Color(0xFF666666)),
        ),
        Text(
          value,
          style: TextStyle(fontSize: 35 * s, fontWeight: FontWeight.bold, color: const Color(0xFF333333)),
        ),
      ],
    );
  }

  Widget _buildCancelButton() {
    return Container(
      height: 200 * widget.scale,
      decoration: BoxDecoration(
        color: const Color(0xFFE0E0E0),
        borderRadius: BorderRadius.circular(25 * widget.scale),
        border: Border.all(
          color: const Color(0xFF000000),
          width: 2 * widget.scale,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => Navigator.of(context).pop(),
          borderRadius: BorderRadius.circular(25 * widget.scale),
          child: Center(
            child: Text(
              '취소',
              style: TextStyle(
                fontSize: 44 * widget.scale,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompleteButton() {
    final isEnabled = _selectedMenu != null;

    return Container(
      height: 200 * widget.scale,
      decoration: BoxDecoration(
        color: isEnabled
            ? const Color(0xFFFF9800)
            : const Color(0xFFE0E0E0),
        borderRadius: BorderRadius.circular(25 * widget.scale),
        border: Border.all(
          color: const Color(0xFF000000),
          width: 2 * widget.scale,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: isEnabled ? _completeSelection : null,
          borderRadius: BorderRadius.circular(25 * widget.scale),
          child: Center(
            child: Text(
              '선택완료',
              style: TextStyle(
                fontSize: 44 * widget.scale,
                fontWeight: FontWeight.bold,
                color: isEnabled
                    ? const Color(0xFFFFFFFF)
                    : const Color(0xFF999999),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _completeSelection() {
    if (_selectedMenu != null) {
      widget.onMenuSelected(_selectedMenu!);
      Navigator.of(context).pop();
    }
  }
}

