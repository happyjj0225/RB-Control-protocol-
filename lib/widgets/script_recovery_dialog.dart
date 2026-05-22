import 'package:flutter/material.dart';

import '../services/tcp_service.dart';

class ScriptRecoveryDialog extends StatefulWidget {
  final double scale;

  const ScriptRecoveryDialog({super.key, required this.scale});

  @override
  State<ScriptRecoveryDialog> createState() => _ScriptRecoveryDialogState();
}

class _ScriptRecoveryDialogState extends State<ScriptRecoveryDialog> {
  final TcpService _tcp = TcpService.instance;

  bool _gripperDone = false;
  bool _directTeachStarted = false;
  bool _directTeachDone = false;
  bool _scriptRunDone = false;
  bool _busy = false;
  String _status = '스크립트가 예기치 않게 정지되었습니다';

  Future<void> _runBusy(String status, Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = status;
    });
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openGripper() async {
    await _runBusy('그리퍼 여는 중...', () async {
      await _tcp.controlGripper('open_1');
      await Future.delayed(const Duration(seconds: 7));
      setState(() {
        _gripperDone = true;
        _status = '그리퍼 열기 완료';
      });
    });
  }

  Future<void> _startDirectTeach() async {
    await _runBusy('직접교시 시작 중...', () async {
      await _tcp.startDirectTeach();
      setState(() {
        _directTeachStarted = true;
        _status = '로봇을 수동으로 이동한 뒤 교시 완료를 누르세요';
      });
    });
  }

  Future<void> _stopDirectTeach() async {
    await _runBusy('직접교시 완료 중...', () async {
      await _tcp.stopDirectTeach();
      setState(() {
        _directTeachStarted = false;
        _directTeachDone = true;
        _status = '직접교시 완료';
      });
    });
  }

  Future<void> _runScript() async {
    await _runBusy('스크립트 실행 중...', () async {
      _tcp.setRunningState(false);
      await _tcp.runScript();
      setState(() {
        _scriptRunDone = true;
        _status = '스크립트 실행 완료';
      });
      if (mounted) Navigator.of(context).pop(true);
    });
  }

  Widget _buildStep({
    required int number,
    required String title,
    required bool done,
    required bool enabled,
    required String buttonText,
    required Future<void> Function() onPressed,
  }) {
    final s = widget.scale;
    return Container(
      margin: EdgeInsets.only(bottom: 16 * s),
      padding: EdgeInsets.all(18 * s),
      decoration: BoxDecoration(
        color: done ? const Color(0xFFE8F5E9) : Colors.white,
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(
          color: done ? const Color(0xFF22C55E) : const Color(0xFFE0E0E0),
          width: 2,
        ),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 24 * s,
            backgroundColor: done
                ? const Color(0xFF22C55E)
                : const Color(0xFF757575),
            child: Text(
              done ? '✓' : '$number',
              style: TextStyle(color: Colors.white, fontSize: 22 * s),
            ),
          ),
          SizedBox(width: 18 * s),
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontSize: 28 * s, fontWeight: FontWeight.bold),
            ),
          ),
          SizedBox(
            width: 230 * s,
            height: 64 * s,
            child: ElevatedButton(
              onPressed: enabled && !_busy && !done
                  ? () {
                      onPressed();
                    }
                  : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF3B82F6),
                foregroundColor: Colors.white,
                disabledBackgroundColor: const Color(0xFFBDBDBD),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10 * s),
                ),
              ),
              child: Text(buttonText, style: TextStyle(fontSize: 22 * s)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.scale;
    return Dialog(
      insetPadding: EdgeInsets.all(80 * s),
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20 * s),
      ),
      child: SizedBox(
        width: 900 * s,
        child: Padding(
          padding: EdgeInsets.all(32 * s),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '스크립트 복구',
                style: TextStyle(fontSize: 40 * s, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: 14 * s),
              Text(
                _status,
                style: TextStyle(
                  fontSize: 24 * s,
                  color: const Color(0xFF555555),
                ),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: 28 * s),
              _buildStep(
                number: 1,
                title: '그리퍼 열기',
                done: _gripperDone,
                enabled: true,
                buttonText: '열기',
                onPressed: _openGripper,
              ),
              _buildStep(
                number: 2,
                title: _directTeachStarted ? '직접교시 진행 중' : '직접교시',
                done: _directTeachDone,
                enabled: _gripperDone,
                buttonText: _directTeachStarted ? '교시 완료' : '교시 시작',
                onPressed: _directTeachStarted
                    ? _stopDirectTeach
                    : _startDirectTeach,
              ),
              _buildStep(
                number: 3,
                title: '스크립트 실행',
                done: _scriptRunDone,
                enabled: _directTeachDone,
                buttonText: '실행',
                onPressed: _runScript,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
