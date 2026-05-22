import 'package:flutter/material.dart';
import '../config/menu_config.dart';
import '../services/config_service.dart';

class _TimeInfoItem {
  final String label;
  final String value;
  final Color color;
  const _TimeInfoItem(this.label, this.value, this.color);
}

class ChickenMenuPopup extends StatefulWidget {
  final double scale;
  final Function(MenuConfig) onMenuSelected;

  const ChickenMenuPopup({
    super.key,
    required this.scale,
    required this.onMenuSelected,
  });

  @override
  State<ChickenMenuPopup> createState() => _ChickenMenuPopupState();
}

class _ChickenMenuPopupState extends State<ChickenMenuPopup> {
  MenuConfig? _selectedMenu;
  List<MenuConfig> _allMenus = [];

  @override
  void initState() {
    super.initState();
    _loadMenuData();
  }

  Future<void> _loadMenuData() async {
    MenuConfigRepository.clearCache();
    final menus = await ConfigService.loadMenuConfig(forceReload: true);
    if (!mounted) return;
    setState(() {
      _allMenus = menus;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        width: 1914 * widget.scale,
        height: 1560 * widget.scale,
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
            Center(
              child: Text(
                '조리',
                style: TextStyle(
                  fontSize: 65 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                  letterSpacing: 2 * widget.scale,
                ),
              ),
            ),
            SizedBox(height: 10 * widget.scale),
            Container(
              height: 2 * widget.scale,
              color: const Color(0xFFE0E0E0),
              margin: EdgeInsets.symmetric(vertical: 10 * widget.scale),
            ),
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
            _buildMenuSelection(),
            SizedBox(height: 15 * widget.scale),
            _buildMenuTimeInfo(),
            const Spacer(),
            Row(
              children: [
                Expanded(child: _buildCancelButton()),
                SizedBox(width: 20 * widget.scale),
                Expanded(child: _buildCompleteButton()),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuSelection() {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '메뉴 선택 (1개 필수)',
            style: TextStyle(
              fontSize: 35 * widget.scale,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
          SizedBox(height: 15 * widget.scale),
          Expanded(
            child: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 20 * widget.scale),
                child: _allMenus.isEmpty
                    ? Padding(
                        padding: EdgeInsets.only(top: 80 * widget.scale),
                        child: Center(
                          child: Text(
                            '추가된 메뉴가 없습니다',
                            style: TextStyle(
                              fontSize: 34 * widget.scale,
                              fontWeight: FontWeight.bold,
                              color: const Color(0xFF777777),
                            ),
                          ),
                        ),
                      )
                    : Wrap(
                        spacing: 25 * widget.scale,
                        runSpacing: 20 * widget.scale,
                        alignment: WrapAlignment.start,
                        crossAxisAlignment: WrapCrossAlignment.start,
                        children: _allMenus.map((menu) {
                          final isSelected = _selectedMenu?.name == menu.name;
                          return _buildSelectionButton(
                            text: menu.displayName,
                            isSelected: isSelected,
                            onTap: () {
                              setState(() {
                                _selectedMenu = menu;
                              });
                            },
                          );
                        }).toList(),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionButton({
    required String text,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(30 * widget.scale),
        child: Container(
          width: 335 * widget.scale,
          height: 191 * widget.scale,
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFFFFD700)
                : const Color(0xFFF5F5F5),
            borderRadius: BorderRadius.circular(30 * widget.scale),
            border: Border.all(
              color: isSelected
                  ? const Color(0xFFFFA500)
                  : const Color(0xFF000000),
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 10 * widget.scale),
              child: Text(
                text.replaceAll(' + ', '\n'),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 38 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF333333),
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
    final menu = _selectedMenu;
    if (menu == null) return const SizedBox.shrink();

    final s = widget.scale;
    final items = <_TimeInfoItem>[
      _TimeInfoItem(
        '총 조리',
        _formatMinSec(menu.cookTime),
        const Color(0xFF2196F3),
      ),
      _TimeInfoItem(
        '흔들기',
        menu.shapeStartRemainingTime > 0
            ? '남은 ${_formatMinSec(menu.shapeStartRemainingTime)}'
            : '없음',
        const Color(0xFF4CAF50),
      ),
    ];

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 20 * s, vertical: 12 * s),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F5F5),
        borderRadius: BorderRadius.circular(15 * s),
        border: Border.all(color: const Color(0xFFDDDDDD), width: 1),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: items.map((item) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10 * s,
                height: 10 * s,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: item.color,
                ),
              ),
              SizedBox(width: 8 * s),
              Text(
                '${item.label}: ',
                style: TextStyle(
                  fontSize: 35 * s,
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFF666666),
                ),
              ),
              Text(
                item.value,
                style: TextStyle(
                  fontSize: 35 * s,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF333333),
                ),
              ),
            ],
          );
        }).toList(),
      ),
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
        color: isEnabled ? const Color(0xFFFF9800) : const Color(0xFFE0E0E0),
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
    final menu = _selectedMenu;
    if (menu == null) return;

    widget.onMenuSelected(menu);
    Navigator.of(context).pop();
  }
}
