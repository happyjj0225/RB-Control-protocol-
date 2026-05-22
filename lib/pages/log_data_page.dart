import 'package:flutter/material.dart';
import 'dart:async';
import '../services/log_service.dart';
import '../services/tcp_service.dart';

class LogDataPage extends StatefulWidget {
  final double scale;

  const LogDataPage({super.key, required this.scale});

  @override
  State<LogDataPage> createState() => _LogDataPageState();
}

class _LogDataPageState extends State<LogDataPage> {
  final LogService _logService = LogService.instance;
  final TcpService _tcpService = TcpService.instance;
  final ScrollController _scrollController = ScrollController();
  StreamSubscription<LogEntry>? _logSubscription;
  StreamSubscription<int>? _queueSubscription;
  Timer? _queueRefreshTimer;

  // 탭 관리: 0 = 실시간, 1 = 파일 조회, 2 = 대기열
  int _currentTab = 0;

  // 파일 조회용
  List<String> _folders = [];
  List<String> _files = [];
  String? _selectedFolder;
  String? _selectedFile;
  String _fileContent = '';
  bool _isLoadingFiles = false;

  // 필터
  Set<LogType> _selectedTypes = LogType.values.toSet();

  // 대기열 히스토리 (최근 변경 기록)
  final List<_QueueSnapshot> _queueHistory = [];
  static const int _maxQueueHistory = 100;

  @override
  void initState() {
    super.initState();
    _subscribeToLogs();
    _loadFolders();
    _subscribeToQueue();
  }

  void _subscribeToQueue() {
    // 큐 변경 시 히스토리에 스냅샷 추가
    _queueSubscription = _tcpService.queueUpdateStream.listen((_) {
      if (mounted) {
        _addQueueSnapshot();
        setState(() {});
      }
    });
    // 1초마다 UI 갱신 (RUNNING 상태, 일시정지 상태 등 실시간 반영)
    _queueRefreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _currentTab == 2) {
        setState(() {});
      }
    });
  }

  void _addQueueSnapshot() {
    final commands = _tcpService.queueCommands;
    final executing = _tcpService.currentExecutingCommand;
    final snapshot = _QueueSnapshot(
      timestamp: DateTime.now(),
      commands: List.from(commands),
      executingCommand: executing,
      isRunning: _tcpService.isRunning,
      isPaused: _tcpService.isQueuePaused,
    );
    _queueHistory.add(snapshot);
    if (_queueHistory.length > _maxQueueHistory) {
      _queueHistory.removeAt(0);
    }
  }

  void _subscribeToLogs() {
    _logSubscription = _logService.logStream.listen((entry) {
      if (mounted) {
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              _scrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
            );
          }
        });
      }
    });
  }

  Future<void> _loadFolders() async {
    final folders = await _logService.getLogFolders();
    if (mounted) {
      setState(() {
        _folders = folders;
      });
    }
  }

  Future<void> _loadFiles(String folder) async {
    setState(() {
      _isLoadingFiles = true;
      _selectedFolder = folder;
      _selectedFile = null;
      _fileContent = '';
    });

    final files = await _logService.getLogFiles(folder);
    if (mounted) {
      setState(() {
        _files = files;
        _isLoadingFiles = false;
      });
    }
  }

  Future<void> _loadFileContent(String fileName) async {
    if (_selectedFolder == null) return;

    setState(() {
      _selectedFile = fileName;
      _isLoadingFiles = true;
    });

    final content = await _logService.readLogFile(_selectedFolder!, fileName);
    if (mounted) {
      setState(() {
        _fileContent = content;
        _isLoadingFiles = false;
      });
    }
  }

  Color _getLogTypeColor(LogType type) {
    switch (type) {
      case LogType.info:
        return const Color(0xFF3B82F6); // 파란색
      case LogType.command:
        return const Color(0xFF10B981); // 초록색
      case LogType.response:
        return const Color(0xFF8B5CF6); // 보라색
      case LogType.error:
        return const Color(0xFFEF4444); // 빨간색
      case LogType.warning:
        return const Color(0xFFF59E0B); // 주황색
      case LogType.system:
        return const Color(0xFF6B7280); // 회색
    }
  }

  String _getLogTypeName(LogType type) {
    switch (type) {
      case LogType.info:
        return '정보';
      case LogType.command:
        return '명령';
      case LogType.response:
        return '응답';
      case LogType.error:
        return '에러';
      case LogType.warning:
        return '경고';
      case LogType.system:
        return '시스템';
    }
  }

  @override
  void dispose() {
    _logSubscription?.cancel();
    _queueSubscription?.cancel();
    _queueRefreshTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF8FAFC),
      child: Column(
        children: [
          // 상단 헤더
          _buildHeader(),
          // 내용
          Expanded(
            child: _currentTab == 0
                ? _buildRealtimeView()
                : _currentTab == 1
                    ? _buildFileView()
                    : _buildQueueView(),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      height: 120 * widget.scale, // 더 크게 (100 -> 120)
      padding: EdgeInsets.symmetric(horizontal: 40 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          // 탭 버튼들
          _buildTabButton(0, '실시간', Icons.radio_button_checked),
          SizedBox(width: 20 * widget.scale),
          _buildTabButton(1, '기록 조회', Icons.folder_open),
          SizedBox(width: 20 * widget.scale),
          _buildQueueTabButton(),
          SizedBox(width: 40 * widget.scale),
          // 필터 (실시간 탭에서만)
          if (_currentTab == 0) ...[
            Container(
              height: 60 * widget.scale, // 더 크게 (50 -> 60)
              width: 2,
              color: const Color(0xFFE5E7EB),
            ),
            SizedBox(width: 30 * widget.scale),
            ..._buildFilterChips(),
          ],
          const Spacer(),
          // 로그 개수
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 24 * widget.scale,
              vertical: 12 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(12 * widget.scale),
            ),
            child: Text(
              '${_logService.logs.length}개',
              style: TextStyle(
                fontSize: 36 * widget.scale, // 더 크게 (28 -> 36)
                fontWeight: FontWeight.w600,
                color: const Color(0xFF475569),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabButton(int index, String label, IconData icon) {
    final isSelected = _currentTab == index;
    return GestureDetector(
      onTap: () {
        setState(() {
          _currentTab = index;
        });
        if (index == 1) {
          _loadFolders();
        }
      },
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 40 * widget.scale, // 더 크게 (32 -> 40)
          vertical: 20 * widget.scale, // 더 크게 (16 -> 20)
        ),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF1E293B) : Colors.transparent,
          borderRadius: BorderRadius.circular(12 * widget.scale),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              color: isSelected ? Colors.white : const Color(0xFF94A3B8),
              size: 40 * widget.scale, // 더 크게 (32 -> 40)
            ),
            SizedBox(width: 12 * widget.scale),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : const Color(0xFF64748B),
                fontSize: 36 * widget.scale, // 더 크게 (28 -> 36)
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildFilterChips() {
    return LogType.values.map((type) {
      final isSelected = _selectedTypes.contains(type);
      return Padding(
        padding: EdgeInsets.only(right: 12 * widget.scale),
        child: GestureDetector(
          onTap: () {
            setState(() {
              if (isSelected) {
                _selectedTypes.remove(type);
              } else {
                _selectedTypes.add(type);
              }
            });
          },
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 28 * widget.scale, // 더 크게 (20 -> 28)
              vertical: 14 * widget.scale, // 더 크게 (10 -> 14)
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? _getLogTypeColor(type).withValues(alpha: 0.15)
                  : const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(8 * widget.scale),
              border: Border.all(
                color: isSelected
                    ? _getLogTypeColor(type)
                    : const Color(0xFFE2E8F0),
                width: 2,
              ),
            ),
            child: Text(
              _getLogTypeName(type),
              style: TextStyle(
                fontSize: 32 * widget.scale, // 더 크게 (24 -> 32)
                fontWeight: FontWeight.w600,
                color: isSelected
                    ? _getLogTypeColor(type)
                    : const Color(0xFF94A3B8),
              ),
            ),
          ),
        ),
      );
    }).toList();
  }

  Widget _buildRealtimeView() {
    final filteredLogs = _logService.logs
        .where((log) => _selectedTypes.contains(log.type))
        .toList();

    if (filteredLogs.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.article_outlined,
              size: 120 * widget.scale,
              color: const Color(0xFFCBD5E1),
            ),
            SizedBox(height: 30 * widget.scale),
            Text(
              '로그가 없습니다',
              style: TextStyle(
                fontSize: 36 * widget.scale,
                fontWeight: FontWeight.w500,
                color: const Color(0xFF94A3B8),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: EdgeInsets.all(30 * widget.scale),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * widget.scale),
        border: Border.all(color: const Color(0xFFE2E8F0), width: 1),
      ),
      child: Column(
        children: [
          // 헤더
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 24 * widget.scale,
              vertical: 16 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(11 * widget.scale),
                topRight: Radius.circular(11 * widget.scale),
              ),
            ),
            child: Row(
              children: [
                Text(
                  '시간',
                  style: TextStyle(
                    fontSize: 24 * widget.scale,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                SizedBox(width: 24 * widget.scale),
                SizedBox(
                  width: 80 * widget.scale,
                  child: Text(
                    '유형',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                SizedBox(width: 24 * widget.scale),
                Expanded(
                  child: Text(
                    '내용',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 로그 목록
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              itemCount: filteredLogs.length,
              itemBuilder: (context, index) {
                return _buildLogItem(filteredLogs[index], index);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogItem(LogEntry entry, int index) {
    final timeStr =
        '${entry.timestamp.hour.toString().padLeft(2, '0')}:${entry.timestamp.minute.toString().padLeft(2, '0')}:${entry.timestamp.second.toString().padLeft(2, '0')}';
    final isEven = index % 2 == 0;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 24 * widget.scale,
        vertical: 14 * widget.scale,
      ),
      decoration: BoxDecoration(
        color: isEven ? Colors.white : const Color(0xFFF8FAFC),
        border: Border(
          bottom: BorderSide(
            color: const Color(0xFFE2E8F0),
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          // 시간
          Text(
            timeStr,
            style: TextStyle(
              fontSize: 26 * widget.scale,
              fontFamily: 'monospace',
              fontWeight: FontWeight.w500,
              color: const Color(0xFF64748B),
            ),
          ),
          SizedBox(width: 24 * widget.scale),
          // 타입
          Container(
            width: 80 * widget.scale,
            child: Text(
              entry.typeString,
              style: TextStyle(
                fontSize: 26 * widget.scale,
                fontWeight: FontWeight.w700,
                color: _getLogTypeColor(entry.type),
              ),
            ),
          ),
          SizedBox(width: 24 * widget.scale),
          // 메시지
          Expanded(
            child: Text(
              entry.details != null
                  ? '${entry.message}  ${entry.details}'
                  : entry.message,
              style: TextStyle(
                fontSize: 26 * widget.scale,
                fontWeight: FontWeight.w500,
                color: const Color(0xFF1E293B),
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFileView() {
    return Row(
      children: [
        // 왼쪽: 폴더 + 파일 목록
        Container(
          width: 500 * widget.scale,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border(
              right: BorderSide(
                color: const Color(0xFFE2E8F0),
                width: 1,
              ),
            ),
          ),
          child: Column(
            children: [
              // 폴더 섹션
              _buildSectionHeader('날짜', Icons.calendar_today),
              Expanded(
                flex: 1,
                child: _folders.isEmpty
                    ? _buildEmptyState('폴더 없음')
                    : ListView.builder(
                        padding: EdgeInsets.symmetric(vertical: 10 * widget.scale),
                        itemCount: _folders.length,
                        itemBuilder: (context, index) {
                          final folder = _folders[index];
                          final isSelected = _selectedFolder == folder;
                          return _buildListItem(
                            folder,
                            Icons.folder,
                            isSelected,
                            () => _loadFiles(folder),
                          );
                        },
                      ),
              ),
              Divider(height: 1, color: const Color(0xFFE2E8F0)),
              // 파일 섹션
              _buildSectionHeader('파일', Icons.description),
              Expanded(
                flex: 1,
                child: _files.isEmpty
                    ? _buildEmptyState('파일 없음')
                    : ListView.builder(
                        padding: EdgeInsets.symmetric(vertical: 10 * widget.scale),
                        itemCount: _files.length,
                        itemBuilder: (context, index) {
                          final file = _files[index];
                          final isSelected = _selectedFile == file;
                          final isCurrentSession =
                              _logService.currentLogFilePath?.endsWith(file) ?? false;
                          return _buildListItem(
                            file.replaceAll('.log', ''),
                            Icons.article,
                            isSelected,
                            () => _loadFileContent(file),
                            isHighlighted: isCurrentSession,
                            subtitle: isCurrentSession ? '현재 세션' : null,
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        // 오른쪽: 파일 내용
        Expanded(
          child: Container(
            color: const Color(0xFFF8FAFC),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 파일명 헤더
                Container(
                  padding: EdgeInsets.all(30 * widget.scale),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      bottom: BorderSide(
                        color: const Color(0xFFE2E8F0),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.article_outlined,
                        size: 36 * widget.scale,
                        color: const Color(0xFF64748B),
                      ),
                      SizedBox(width: 16 * widget.scale),
                      Text(
                        _selectedFile?.replaceAll('.log', '') ?? '파일을 선택하세요',
                        style: TextStyle(
                          fontSize: 32 * widget.scale,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF1E293B),
                        ),
                      ),
                    ],
                  ),
                ),
                // 파일 내용
                Expanded(
                  child: _isLoadingFiles
                      ? const Center(child: CircularProgressIndicator())
                      : _fileContent.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.folder_open,
                                    size: 100 * widget.scale,
                                    color: const Color(0xFFCBD5E1),
                                  ),
                                  SizedBox(height: 20 * widget.scale),
                                  Text(
                                    '파일을 선택하세요',
                                    style: TextStyle(
                                      fontSize: 32 * widget.scale,
                                      color: const Color(0xFF94A3B8),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : SingleChildScrollView(
                              padding: EdgeInsets.all(30 * widget.scale),
                              child: Container(
                                width: double.infinity,
                                padding: EdgeInsets.all(30 * widget.scale),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(16 * widget.scale),
                                ),
                                child: SelectableText(
                                  _fileContent,
                                  style: TextStyle(
                                    fontSize: 26 * widget.scale,
                                    fontFamily: 'monospace',
                                    height: 1.8,
                                    color: const Color(0xFF334155),
                                  ),
                                ),
                              ),
                            ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    return Container(
      padding: EdgeInsets.all(24 * widget.scale),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        border: Border(
          bottom: BorderSide(
            color: const Color(0xFFE2E8F0),
            width: 1,
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(
            icon,
            size: 28 * widget.scale,
            color: const Color(0xFF64748B),
          ),
          SizedBox(width: 12 * widget.scale),
          Text(
            title,
            style: TextStyle(
              fontSize: 26 * widget.scale,
              fontWeight: FontWeight.w600,
              color: const Color(0xFF475569),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListItem(
    String title,
    IconData icon,
    bool isSelected,
    VoidCallback onTap, {
    bool isHighlighted = false,
    String? subtitle,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 24 * widget.scale,
          vertical: 18 * widget.scale,
        ),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFF3B82F6).withValues(alpha: 0.1)
              : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: isSelected
                  ? const Color(0xFF3B82F6)
                  : Colors.transparent,
              width: 4,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 30 * widget.scale,
              color: isHighlighted
                  ? const Color(0xFF10B981)
                  : (isSelected
                      ? const Color(0xFF3B82F6)
                      : const Color(0xFF94A3B8)),
            ),
            SizedBox(width: 16 * widget.scale),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 26 * widget.scale,
                      fontWeight: isSelected || isHighlighted
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: isSelected
                          ? const Color(0xFF3B82F6)
                          : const Color(0xFF334155),
                    ),
                  ),
                  if (subtitle != null) ...[
                    SizedBox(height: 4 * widget.scale),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 20 * widget.scale,
                        color: const Color(0xFF10B981),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Center(
      child: Text(
        message,
        style: TextStyle(
          fontSize: 26 * widget.scale,
          color: const Color(0xFF94A3B8),
        ),
      ),
    );
  }

  // ── 대기열 탭 버튼 (큐 개수 배지 포함) ──

  Widget _buildQueueTabButton() {
    final isSelected = _currentTab == 2;
    final queueCount = _tcpService.queueLength;
    final isPaused = _tcpService.isQueuePaused;

    return GestureDetector(
      onTap: () {
        setState(() {
          _currentTab = 2;
        });
      },
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 40 * widget.scale,
          vertical: 20 * widget.scale,
        ),
        decoration: BoxDecoration(
          color: isSelected
              ? (isPaused ? const Color(0xFFDC2626) : const Color(0xFF1E293B))
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12 * widget.scale),
        ),
        child: Row(
          children: [
            Icon(
              Icons.queue,
              color: isSelected ? Colors.white : const Color(0xFF94A3B8),
              size: 40 * widget.scale,
            ),
            SizedBox(width: 12 * widget.scale),
            Text(
              '대기열',
              style: TextStyle(
                color: isSelected ? Colors.white : const Color(0xFF64748B),
                fontSize: 36 * widget.scale,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (queueCount > 0) ...[
              SizedBox(width: 10 * widget.scale),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 14 * widget.scale,
                  vertical: 4 * widget.scale,
                ),
                decoration: BoxDecoration(
                  color: isPaused
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFDCFCE7),
                  borderRadius: BorderRadius.circular(20 * widget.scale),
                ),
                child: Text(
                  '$queueCount',
                  style: TextStyle(
                    fontSize: 28 * widget.scale,
                    fontWeight: FontWeight.w700,
                    color: isPaused
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF16A34A),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ── 대기열 뷰 ──

  Widget _buildQueueView() {
    final commands = _tcpService.queueCommands;
    final executing = _tcpService.currentExecutingCommand;
    final isRunning = _tcpService.isRunning;
    final isPaused = _tcpService.isQueuePaused;

    return Container(
      margin: EdgeInsets.all(30 * widget.scale),
      child: Row(
        children: [
          // 왼쪽: 현재 큐 상태
          Expanded(
            flex: 3,
            child: Column(
              children: [
                // 상태 표시줄
                _buildQueueStatusBar(commands.length, isRunning, isPaused, executing),
                SizedBox(height: 20 * widget.scale),
                // 현재 실행 중
                if (executing != null) ...[
                  _buildExecutingCard(executing),
                  SizedBox(height: 20 * widget.scale),
                ],
                // 큐 목록
                Expanded(
                  child: _buildQueueList(commands),
                ),
              ],
            ),
          ),
          SizedBox(width: 30 * widget.scale),
          // 오른쪽: 히스토리
          Expanded(
            flex: 2,
            child: _buildQueueHistory(),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueStatusBar(int count, bool isRunning, bool isPaused, String? executing) {
    return Container(
      padding: EdgeInsets.all(24 * widget.scale),
      decoration: BoxDecoration(
        color: isPaused
            ? const Color(0xFFFEF2F2)
            : isRunning
                ? const Color(0xFFFFFBEB)
                : const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(12 * widget.scale),
        border: Border.all(
          color: isPaused
              ? const Color(0xFFFCA5A5)
              : isRunning
                  ? const Color(0xFFFDE68A)
                  : const Color(0xFFBBF7D0),
          width: 2,
        ),
      ),
      child: Row(
        children: [
          // 상태 아이콘
          Container(
            width: 60 * widget.scale,
            height: 60 * widget.scale,
            decoration: BoxDecoration(
              color: isPaused
                  ? const Color(0xFFDC2626)
                  : isRunning
                      ? const Color(0xFFF59E0B)
                      : const Color(0xFF16A34A),
              shape: BoxShape.circle,
            ),
            child: Icon(
              isPaused
                  ? Icons.pause
                  : isRunning
                      ? Icons.sync
                      : Icons.check_circle,
              color: Colors.white,
              size: 36 * widget.scale,
            ),
          ),
          SizedBox(width: 20 * widget.scale),
          // 상태 텍스트
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isPaused
                    ? '큐 일시정지 (비상정지)'
                    : isRunning
                        ? '명령어 실행 중'
                        : '대기 중',
                style: TextStyle(
                  fontSize: 32 * widget.scale,
                  fontWeight: FontWeight.w700,
                  color: isPaused
                      ? const Color(0xFFDC2626)
                      : isRunning
                          ? const Color(0xFFD97706)
                          : const Color(0xFF16A34A),
                ),
              ),
              SizedBox(height: 4 * widget.scale),
              Text(
                '대기 명령어: $count개',
                style: TextStyle(
                  fontSize: 26 * widget.scale,
                  color: const Color(0xFF64748B),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExecutingCard(String command) {
    return Container(
      padding: EdgeInsets.all(20 * widget.scale),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(12 * widget.scale),
        border: Border.all(color: const Color(0xFFFDE68A), width: 2),
      ),
      child: Row(
        children: [
          Icon(
            Icons.play_circle_fill,
            color: const Color(0xFFF59E0B),
            size: 40 * widget.scale,
          ),
          SizedBox(width: 16 * widget.scale),
          Text(
            '실행 중:',
            style: TextStyle(
              fontSize: 28 * widget.scale,
              fontWeight: FontWeight.w600,
              color: const Color(0xFF92400E),
            ),
          ),
          SizedBox(width: 12 * widget.scale),
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 16 * widget.scale,
              vertical: 8 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(8 * widget.scale),
            ),
            child: Text(
              _commandToKorean(command),
              style: TextStyle(
                fontSize: 30 * widget.scale,
                fontWeight: FontWeight.w700,
                color: const Color(0xFF92400E),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueList(List<String> commands) {
    if (commands.isEmpty) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12 * widget.scale),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.inbox,
                size: 100 * widget.scale,
                color: const Color(0xFFCBD5E1),
              ),
              SizedBox(height: 20 * widget.scale),
              Text(
                '대기열이 비어있습니다',
                style: TextStyle(
                  fontSize: 32 * widget.scale,
                  color: const Color(0xFF94A3B8),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * widget.scale),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          // 헤더
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 24 * widget.scale,
              vertical: 16 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(11 * widget.scale),
                topRight: Radius.circular(11 * widget.scale),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 60 * widget.scale,
                  child: Text(
                    '#',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                SizedBox(width: 16 * widget.scale),
                Expanded(
                  child: Text(
                    '명령어',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                SizedBox(
                  width: 100 * widget.scale,
                  child: Text(
                    '우선순위',
                    style: TextStyle(
                      fontSize: 24 * widget.scale,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 명령어 목록
          Expanded(
            child: ListView.builder(
              itemCount: commands.length,
              itemBuilder: (context, index) {
                final cmd = commands[index];
                final isEmergency = cmd.toUpperCase().startsWith('E_');
                final isEven = index % 2 == 0;

                return Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 24 * widget.scale,
                    vertical: 16 * widget.scale,
                  ),
                  decoration: BoxDecoration(
                    color: isEmergency
                        ? const Color(0xFFFEF2F2)
                        : (isEven ? Colors.white : const Color(0xFFF8FAFC)),
                    border: Border(
                      bottom: BorderSide(
                        color: const Color(0xFFE2E8F0),
                        width: 1,
                      ),
                      left: BorderSide(
                        color: isEmergency
                            ? const Color(0xFFDC2626)
                            : _getCommandColor(cmd),
                        width: 4,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 60 * widget.scale,
                        child: Text(
                          '${index + 1}',
                          style: TextStyle(
                            fontSize: 26 * widget.scale,
                            fontWeight: FontWeight.w600,
                            color: const Color(0xFF94A3B8),
                          ),
                        ),
                      ),
                      SizedBox(width: 16 * widget.scale),
                      Expanded(
                        child: Text(
                          _commandToKorean(cmd),
                          style: TextStyle(
                            fontSize: 28 * widget.scale,
                            fontWeight: FontWeight.w700,
                            color: isEmergency
                                ? const Color(0xFFDC2626)
                                : const Color(0xFF1E293B),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 100 * widget.scale,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10 * widget.scale,
                            vertical: 4 * widget.scale,
                          ),
                          decoration: BoxDecoration(
                            color: _getCommandColor(cmd).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6 * widget.scale),
                          ),
                          child: Text(
                            _getCommandLabel(cmd),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 22 * widget.scale,
                              fontWeight: FontWeight.w600,
                              color: _getCommandColor(cmd),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueHistory() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12 * widget.scale),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          // 헤더
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 24 * widget.scale,
              vertical: 16 * widget.scale,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(11 * widget.scale),
                topRight: Radius.circular(11 * widget.scale),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.history,
                  color: Colors.white,
                  size: 28 * widget.scale,
                ),
                SizedBox(width: 12 * widget.scale),
                Text(
                  '큐 변경 히스토리',
                  style: TextStyle(
                    fontSize: 24 * widget.scale,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_queueHistory.length}건',
                  style: TextStyle(
                    fontSize: 22 * widget.scale,
                    color: const Color(0xFF94A3B8),
                  ),
                ),
              ],
            ),
          ),
          // 히스토리 목록 (최신 먼저)
          Expanded(
            child: _queueHistory.isEmpty
                ? _buildEmptyState('변경 기록 없음')
                : ListView.builder(
                    itemCount: _queueHistory.length,
                    reverse: false,
                    itemBuilder: (context, index) {
                      final snapshot = _queueHistory[_queueHistory.length - 1 - index];
                      final timeStr =
                          '${snapshot.timestamp.hour.toString().padLeft(2, '0')}:'
                          '${snapshot.timestamp.minute.toString().padLeft(2, '0')}:'
                          '${snapshot.timestamp.second.toString().padLeft(2, '0')}';
                      final isEven = index % 2 == 0;

                      return Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: 20 * widget.scale,
                          vertical: 14 * widget.scale,
                        ),
                        decoration: BoxDecoration(
                          color: snapshot.isPaused
                              ? const Color(0xFFFEF2F2)
                              : (isEven ? Colors.white : const Color(0xFFF8FAFC)),
                          border: Border(
                            bottom: BorderSide(
                              color: const Color(0xFFE2E8F0),
                              width: 1,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  timeStr,
                                  style: TextStyle(
                                    fontSize: 22 * widget.scale,
                                    fontFamily: 'monospace',
                                    color: const Color(0xFF64748B),
                                  ),
                                ),
                                SizedBox(width: 12 * widget.scale),
                                if (snapshot.isPaused)
                                  Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 8 * widget.scale,
                                      vertical: 2 * widget.scale,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFCA5A5),
                                      borderRadius: BorderRadius.circular(4 * widget.scale),
                                    ),
                                    child: Text(
                                      '정지',
                                      style: TextStyle(
                                        fontSize: 18 * widget.scale,
                                        fontWeight: FontWeight.w600,
                                        color: const Color(0xFFDC2626),
                                      ),
                                    ),
                                  ),
                                if (snapshot.isRunning && !snapshot.isPaused)
                                  Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 8 * widget.scale,
                                      vertical: 2 * widget.scale,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFDE68A),
                                      borderRadius: BorderRadius.circular(4 * widget.scale),
                                    ),
                                    child: Text(
                                      '실행',
                                      style: TextStyle(
                                        fontSize: 18 * widget.scale,
                                        fontWeight: FontWeight.w600,
                                        color: const Color(0xFFD97706),
                                      ),
                                    ),
                                  ),
                                const Spacer(),
                                Text(
                                  '${snapshot.commands.length}개',
                                  style: TextStyle(
                                    fontSize: 22 * widget.scale,
                                    fontWeight: FontWeight.w600,
                                    color: const Color(0xFF475569),
                                  ),
                                ),
                              ],
                            ),
                            if (snapshot.executingCommand != null) ...[
                              SizedBox(height: 6 * widget.scale),
                              Text(
                                '> ${_commandToKorean(snapshot.executingCommand!)}',
                                style: TextStyle(
                                  fontSize: 22 * widget.scale,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFFD97706),
                                ),
                              ),
                            ],
                            if (snapshot.commands.isNotEmpty) ...[
                              SizedBox(height: 4 * widget.scale),
                              Text(
                                snapshot.commands.map(_commandToKorean).join(', '),
                                style: TextStyle(
                                  fontSize: 20 * widget.scale,
                                  color: const Color(0xFF64748B),
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Color _getCommandColor(String cmd) {
    final upper = cmd.toUpperCase();
    if (upper.startsWith('E_')) return const Color(0xFFDC2626); // 이머전시 - 빨강
    if (upper.startsWith('OUTPUT')) return const Color(0xFFF59E0B); // 꺼내기 - 주황
    if (upper.startsWith('INPUT')) return const Color(0xFF3B82F6); // 넣기 - 파랑
    if (upper.startsWith('MOVE')) return const Color(0xFF8B5CF6); // 이동 - 보라
    if (upper.startsWith('SHAPING')) return const Color(0xFF10B981); // 성형 - 초록
    if (upper.startsWith('SHAKE')) return const Color(0xFF06B6D4); // 흔들기 - 청록
    if (upper.startsWith('CLEAN')) return const Color(0xFF6B7280); // 청소 - 회색
    return const Color(0xFF475569);
  }

  String _getCommandLabel(String cmd) {
    final upper = cmd.toUpperCase();
    if (upper.startsWith('E_SHAPING_OUTPUT')) return '긴급';
    if (upper.startsWith('E_OUTPUT')) return '긴급';
    if (upper.startsWith('OUTPUT')) return '꺼내기';
    if (upper.startsWith('INPUT')) return '넣기';
    if (upper.startsWith('MOVE')) return '이동';
    if (upper.startsWith('SHAPING')) return '성형';
    if (upper.startsWith('SHAKE')) return '흔들기';
    if (upper.startsWith('CLEAN')) return '청소';
    return '기타';
  }

  /// 명령어를 한글로 변환 (예: OUTPUT_4 → "5번 바스켓 꺼내기")
  String _commandToKorean(String cmd) {
    final upper = cmd.toUpperCase();
    // 바스켓 번호 추출 (명령어 끝의 숫자, 0-based → 1-based)
    final numMatch = RegExp(r'(\d+)$').firstMatch(upper);
    final basketNum = numMatch != null ? (int.parse(numMatch.group(1)!) + 1) : null;
    final basketStr = basketNum != null ? '$basketNum번 바스켓' : '';

    if (upper.startsWith('E_SHAPING_OUTPUT')) return '$basketStr 긴급 성형꺼내기';
    if (upper.startsWith('E_OUTPUT')) return '$basketStr 긴급 꺼내기';
    if (upper.startsWith('SHAPING_OUTPUT')) return '$basketStr 성형꺼내기';
    if (upper.startsWith('OUTPUT')) return '$basketStr 꺼내기';
    if (upper.startsWith('INPUT')) return '$basketStr 투입';
    if (upper.startsWith('MOVE')) return '$basketStr 이동';
    if (upper.startsWith('SHAPING2')) return '$basketStr 2차 성형';
    if (upper.startsWith('SHAPING')) return '$basketStr 성형';
    if (upper.startsWith('SHAKE')) return '$basketStr 흔들기';
    if (upper.startsWith('CLEAN_UP')) return '$basketStr 청소 올리기';
    if (upper.startsWith('CLEAN_DOWN')) return '$basketStr 청소 내리기';
    if (upper.startsWith('CLEAN')) return '$basketStr 청소';
    return cmd;
  }
}

// 큐 스냅샷 데이터
class _QueueSnapshot {
  final DateTime timestamp;
  final List<String> commands;
  final String? executingCommand;
  final bool isRunning;
  final bool isPaused;

  _QueueSnapshot({
    required this.timestamp,
    required this.commands,
    this.executingCommand,
    required this.isRunning,
    required this.isPaused,
  });
}
