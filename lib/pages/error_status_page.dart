import 'dart:async';
import 'package:flutter/material.dart';
import '../services/tcp_service.dart';

class ErrorStatusPage extends StatefulWidget {
  final double scale;

  const ErrorStatusPage({super.key, required this.scale});

  @override
  State<ErrorStatusPage> createState() => _ErrorStatusPageState();
}

class _ErrorStatusPageState extends State<ErrorStatusPage> {
  final TcpService _tcpService = TcpService.instance;
  final List<String> _logMessages = [];
  final ScrollController _scrollController = ScrollController();
  StreamSubscription<String>? _serverListenerSubscription;

  // 에러 상태 확인 명령어 목록
  final List<Map<String, String>> _errorCommands = [
    {'name': 'ClearError', 'command': 'ClearError()'},
    {'name': 'GetErrorID', 'command': 'GetErrorID()'},
    {'name': 'EmergencyStop', 'command': 'EmergencyStop()'},
    {'name': 'Stop', 'command': 'Stop()'},
    {'name': 'RobotMode', 'command': 'RobotMode()'},
    {'name': 'LogExportUSB', 'command': 'LogExportUSB()'},
    {'name': 'GetExportStatus', 'command': 'GetExportStatus()'},
  ];

  @override
  void initState() {
    super.initState();
    _setupServerListener();
  }

  void _setupServerListener() {
    // 서버 리스너 스트림 구독하여 응답 받기
    _serverListenerSubscription = _tcpService.serverListenerStream.listen((message) {
      _addLogMessage('응답: $message', isResponse: true);
    });
  }

  @override
  void dispose() {
    _serverListenerSubscription?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _addLogMessage(String message, {bool isResponse = false}) {
    final timestamp = DateTime.now().toString().substring(11, 19);
    setState(() {
      _logMessages.add('[$timestamp] ${isResponse ? "📥" : "📤"} $message');
      // 로그가 너무 많아지면 오래된 것부터 제거 (최대 1000개)
      if (_logMessages.length > 1000) {
        _logMessages.removeAt(0);
      }
    });
    // 자동 스크롤
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendCommand(String commandName, String command) async {
    _addLogMessage('명령어 전송: $command');
    try {
      await _tcpService.sendCommand(command);
    } catch (e) {
      _addLogMessage('오류: $e', isResponse: true);
    }
  }

  void _clearLogs() {
    setState(() {
      _logMessages.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF5F5F5),
      padding: EdgeInsets.all(30 * widget.scale),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 제목
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '에러 상태 확인',
                style: TextStyle(
                  fontSize: 52 * widget.scale,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF000000),
                ),
              ),
              ElevatedButton(
                onPressed: _clearLogs,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF757575),
                  padding: EdgeInsets.symmetric(
                    horizontal: 20 * widget.scale,
                    vertical: 12 * widget.scale,
                  ),
                ),
                child: Text(
                  '로그 지우기',
                  style: TextStyle(
                    fontSize: 28 * widget.scale,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 20 * widget.scale),
          // 명령어 버튼 영역
          Container(
            padding: EdgeInsets.all(20 * widget.scale),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(15 * widget.scale),
              border: Border.all(
                color: const Color(0xFFBDBDBD),
                width: 2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '에러 상태 확인 명령어',
                  style: TextStyle(
                    fontSize: 36 * widget.scale,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF000000),
                  ),
                ),
                SizedBox(height: 15 * widget.scale),
                Wrap(
                  spacing: 15 * widget.scale,
                  runSpacing: 15 * widget.scale,
                  children: _errorCommands.map((cmd) {
                    return ElevatedButton(
                      onPressed: () => _sendCommand(cmd['name']!, cmd['command']!),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2196F3),
                        padding: EdgeInsets.symmetric(
                          horizontal: 25 * widget.scale,
                          vertical: 15 * widget.scale,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10 * widget.scale),
                        ),
                      ),
                      child: Text(
                        cmd['name']!,
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          SizedBox(height: 20 * widget.scale),
          // 로그 창
          Expanded(
            child: Container(
              padding: EdgeInsets.all(20 * widget.scale),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E1E),
                borderRadius: BorderRadius.circular(15 * widget.scale),
                border: Border.all(
                  color: const Color(0xFF424242),
                  width: 2,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '로그',
                    style: TextStyle(
                      fontSize: 36 * widget.scale,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(height: 15 * widget.scale),
                  Expanded(
                    child: Container(
                      padding: EdgeInsets.all(15 * widget.scale),
                      decoration: BoxDecoration(
                        color: const Color(0xFF000000),
                        borderRadius: BorderRadius.circular(10 * widget.scale),
                      ),
                      child: _logMessages.isEmpty
                          ? Center(
                              child: Text(
                                '로그가 없습니다.\n명령어를 전송하면 여기에 표시됩니다.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 32 * widget.scale,
                                  color: const Color(0xFF757575),
                                ),
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollController,
                              itemCount: _logMessages.length,
                              itemBuilder: (context, index) {
                                final message = _logMessages[index];
                                final isResponse = message.contains('📥');
                                return Padding(
                                  padding: EdgeInsets.only(bottom: 8 * widget.scale),
                                  child: Text(
                                    message,
                                    style: TextStyle(
                                      fontSize: 28 * widget.scale,
                                      color: isResponse
                                          ? const Color(0xFF4CAF50) // 응답: 초록색
                                          : const Color(0xFF2196F3), // 명령어: 파란색
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
