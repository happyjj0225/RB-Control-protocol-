import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:image/image.dart' as img;
import '../services/vision_ai_service.dart';

/// 비전 AI 위젯 - USB 카메라로 치킨 오버쿡 실시간 판별
class VisionAiWidget extends StatefulWidget {
  final double scale;

  const VisionAiWidget({super.key, required this.scale});

  @override
  State<VisionAiWidget> createState() => _VisionAiWidgetState();
}

class _VisionAiWidgetState extends State<VisionAiWidget> {
  List<CameraDescription> _cameras = [];
  CameraController? _controller;
  bool _isInitialized = false;
  bool _isAnalyzing = false;
  String _analysisResult = '분석 대기 중...';
  Color _resultColor = Colors.grey;
  String _errorMessage = '';
  int _selectedCameraIndex = 0;
  bool _isModelLoaded = false;
  String _analysisMethod = '초기화 중...';

  // 분석 결과 히스토리
  final List<OvercookAnalysisResult> _analysisHistory = [];

  // 바운딩 박스 표시용 최신 감지 결과
  List<Detection> _currentDetections = [];

  // 실시간 감지
  bool _isRealtimeEnabled = false;
  bool _isStreamingActive = false;
  DateTime _lastProcessedTime = DateTime.now();
  static const int _processIntervalMs = 800; // 800ms 간격 (약 1.2 FPS)
  int _frameCount = 0;
  double _fps = 0;
  Timer? _fpsTimer;

  // 자동 분석 타이머 (폴백용)
  Timer? _autoAnalysisTimer;

  // AI 서비스
  final VisionAiService _aiService = VisionAiService.instance;

  @override
  void initState() {
    super.initState();
    _initializeAll();
  }

  Future<void> _initializeAll() async {
    // AI 모델 초기화
    final modelLoaded = await _aiService.initialize();
    setState(() {
      _isModelLoaded = modelLoaded;
      final modelType = _aiService.modelType;
      _analysisMethod = modelType == 'yolo_onnx'
          ? 'YOLO (ONNX)'
          : modelType == 'yolo_tflite'
              ? 'YOLO (TFLite)'
              : '모델 미로드';
    });

    // 카메라 초기화
    await _initializeCameras();
  }

  Future<void> _initializeCameras() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isNotEmpty) {
        await _initializeCamera(_selectedCameraIndex);
      } else {
        setState(() {
          _errorMessage = '연결된 카메라가 없습니다.\nUSB 카메라를 연결해주세요.';
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = '카메라 초기화 실패: $e';
      });
      debugPrint('카메라 초기화 오류: $e');
    }
  }

  Future<void> _initializeCamera(int index) async {
    if (_cameras.isEmpty || index >= _cameras.length) return;

    // 실시간 감지 중이면 먼저 중지
    await _stopRealtimeDetection();

    // 기존 컨트롤러 정리
    await _controller?.dispose();

    _controller = CameraController(
      _cameras[index],
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.bgra8888,
    );

    try {
      await _controller!.initialize();
      setState(() {
        _isInitialized = true;
        _selectedCameraIndex = index;
        _errorMessage = '';
      });
    } catch (e) {
      setState(() {
        _errorMessage = '카메라 시작 실패: $e';
        _isInitialized = false;
      });
      debugPrint('카메라 시작 오류: $e');
    }
  }

  // ========== 실시간 감지 ==========

  Future<void> _startRealtimeDetection() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isStreamingActive) return;

    try {
      await _controller!.startImageStream(_onCameraFrame);
      _frameCount = 0;
      _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() {
            _fps = _frameCount.toDouble();
            _frameCount = 0;
          });
        }
      });
      setState(() {
        _isStreamingActive = true;
        _isRealtimeEnabled = true;
      });
      debugPrint('[VisionAI] 실시간 감지 시작');
    } catch (e) {
      debugPrint('[VisionAI] 스트림 시작 실패: $e');
      // 스트림 실패 시 타이머 기반 폴백
      _startTimerBasedDetection();
    }
  }

  Future<void> _stopRealtimeDetection() async {
    _fpsTimer?.cancel();
    _fpsTimer = null;
    _autoAnalysisTimer?.cancel();
    _autoAnalysisTimer = null;

    if (_isStreamingActive && _controller != null) {
      try {
        await _controller!.stopImageStream();
      } catch (e) {
        debugPrint('[VisionAI] 스트림 정지 오류: $e');
      }
    }

    if (mounted) {
      setState(() {
        _isStreamingActive = false;
        _isRealtimeEnabled = false;
        _currentDetections = [];
        _fps = 0;
      });
    }
    debugPrint('[VisionAI] 실시간 감지 중지');
  }

  /// 타이머 기반 폴백 (startImageStream 미지원 시)
  void _startTimerBasedDetection() {
    _autoAnalysisTimer?.cancel();
    _autoAnalysisTimer = Timer.periodic(
      const Duration(milliseconds: 1000),
      (timer) {
        if (!_isAnalyzing && mounted) {
          _captureAndAnalyze();
        }
      },
    );
    setState(() {
      _isRealtimeEnabled = true;
    });
    debugPrint('[VisionAI] 타이머 기반 실시간 감지 시작 (1초 간격)');
  }

  void _onCameraFrame(CameraImage cameraImage) {
    final now = DateTime.now();
    if (now.difference(_lastProcessedTime).inMilliseconds < _processIntervalMs) {
      return;
    }
    if (_isAnalyzing) return;

    _lastProcessedTime = now;
    _processStreamFrame(cameraImage);
  }

  Future<void> _processStreamFrame(CameraImage cameraImage) async {
    if (_isAnalyzing) return;
    _isAnalyzing = true;

    try {
      // CameraImage → JPEG 바이트로 변환
      final Uint8List? imageBytes = await _convertCameraImageToJpeg(cameraImage);

      if (imageBytes != null) {
        final result = await _aiService.analyzeImage(imageBytes);

        if (mounted) {
          _frameCount++;
          setState(() {
            _currentDetections = result.detections;
            _analysisResult = result.message;
            _resultColor = result.color;

            // 히스토리에 5초마다 추가
            if (_analysisHistory.isEmpty ||
                DateTime.now().difference(DateTime.now()).inSeconds.abs() >= 0) {
              if (_analysisHistory.isEmpty ||
                  _analysisHistory.first.timestamp != result.timestamp) {
                _analysisHistory.insert(0, result);
                if (_analysisHistory.length > 20) {
                  _analysisHistory.removeLast();
                }
              }
            }
          });
        }
      }
    } catch (e) {
      debugPrint('[VisionAI] 실시간 분석 오류: $e');
    } finally {
      _isAnalyzing = false;
    }
  }

  /// CameraImage → JPEG 바이트로 변환
  Future<Uint8List?> _convertCameraImageToJpeg(CameraImage cameraImage) async {
    try {
      img.Image? convertedImage;

      if (cameraImage.format.group == ImageFormatGroup.bgra8888) {
        // Windows / iOS: BGRA8888 형식
        convertedImage = img.Image.fromBytes(
          width: cameraImage.width,
          height: cameraImage.height,
          bytes: cameraImage.planes[0].bytes.buffer,
          order: img.ChannelOrder.bgra,
        );
      } else if (cameraImage.format.group == ImageFormatGroup.yuv420) {
        // Android: YUV420 형식
        convertedImage = _convertYUV420ToImage(cameraImage);
      } else if (cameraImage.format.group == ImageFormatGroup.nv21) {
        // Android: NV21 형식
        convertedImage = _convertNV21ToImage(cameraImage);
      } else {
        debugPrint('[VisionAI] 지원하지 않는 이미지 형식: ${cameraImage.format.group}');
        return null;
      }

      if (convertedImage != null) {
        // 별도 isolate에서 JPEG 인코딩 (UI 스레드 블로킹 방지)
        return await compute(_encodeToJpeg, convertedImage);
      }
    } catch (e) {
      debugPrint('[VisionAI] 이미지 변환 오류: $e');
    }
    return null;
  }

  /// JPEG 인코딩 (isolate에서 실행)
  static Uint8List _encodeToJpeg(img.Image image) {
    return Uint8List.fromList(img.encodeJpg(image, quality: 75));
  }

  /// YUV420 → img.Image 변환
  img.Image? _convertYUV420ToImage(CameraImage cameraImage) {
    try {
      final int width = cameraImage.width;
      final int height = cameraImage.height;
      final yPlane = cameraImage.planes[0];
      final uPlane = cameraImage.planes[1];
      final vPlane = cameraImage.planes[2];

      final image = img.Image(width: width, height: height);

      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          final int yIndex = y * yPlane.bytesPerRow + x;
          final int uvIndex = (y ~/ 2) * uPlane.bytesPerRow + (x ~/ 2);

          final int yValue = yPlane.bytes[yIndex];
          final int uValue = uPlane.bytes[uvIndex];
          final int vValue = vPlane.bytes[uvIndex];

          // YUV → RGB 변환
          int r = (yValue + 1.370705 * (vValue - 128)).round().clamp(0, 255);
          int g = (yValue - 0.337633 * (uValue - 128) - 0.698001 * (vValue - 128))
              .round()
              .clamp(0, 255);
          int b = (yValue + 1.732446 * (uValue - 128)).round().clamp(0, 255);

          image.setPixelRgba(x, y, r, g, b, 255);
        }
      }
      return image;
    } catch (e) {
      debugPrint('[VisionAI] YUV420 변환 오류: $e');
      return null;
    }
  }

  /// NV21 → img.Image 변환
  img.Image? _convertNV21ToImage(CameraImage cameraImage) {
    try {
      final int width = cameraImage.width;
      final int height = cameraImage.height;
      final yPlane = cameraImage.planes[0];
      final uvPlane = cameraImage.planes[1];

      final image = img.Image(width: width, height: height);

      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          final int yIndex = y * yPlane.bytesPerRow + x;
          final int uvIndex = (y ~/ 2) * uvPlane.bytesPerRow + (x ~/ 2) * 2;

          final int yValue = yPlane.bytes[yIndex];
          final int vValue = uvPlane.bytes[uvIndex];
          final int uValue = uvPlane.bytes[uvIndex + 1];

          int r = (yValue + 1.370705 * (vValue - 128)).round().clamp(0, 255);
          int g = (yValue - 0.337633 * (uValue - 128) - 0.698001 * (vValue - 128))
              .round()
              .clamp(0, 255);
          int b = (yValue + 1.732446 * (uValue - 128)).round().clamp(0, 255);

          image.setPixelRgba(x, y, r, g, b, 255);
        }
      }
      return image;
    } catch (e) {
      debugPrint('[VisionAI] NV21 변환 오류: $e');
      return null;
    }
  }

  // ========== 단일 캡처 분석 ==========

  Future<void> _captureAndAnalyze() async {
    if (_controller == null || !_controller!.value.isInitialized) {
      setState(() {
        _analysisResult = '카메라가 준비되지 않았습니다';
        _resultColor = Colors.red;
      });
      return;
    }

    if (_isStreamingActive) return; // 스트리밍 중에는 takePicture 불가

    setState(() {
      _isAnalyzing = true;
      _analysisResult = '분석 중...';
      _resultColor = Colors.orange;
    });

    try {
      final XFile image = await _controller!.takePicture();
      final Uint8List imageBytes = await image.readAsBytes();
      final result = await _aiService.analyzeImage(imageBytes);

      setState(() {
        _analysisResult = result.message;
        _resultColor = result.color;
        _isAnalyzing = false;
        _currentDetections = result.detections;

        _analysisHistory.insert(0, result);
        if (_analysisHistory.length > 20) {
          _analysisHistory.removeLast();
        }
      });
    } catch (e) {
      setState(() {
        _analysisResult = '분석 실패: $e';
        _resultColor = Colors.red;
        _isAnalyzing = false;
      });
      debugPrint('이미지 분석 오류: $e');
    }
  }

  void _toggleRealtimeDetection() {
    if (_isRealtimeEnabled) {
      _stopRealtimeDetection();
    } else {
      _startRealtimeDetection();
    }
  }

  @override
  void dispose() {
    _stopRealtimeDetection();
    _autoAnalysisTimer?.cancel();
    _fpsTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = widget.scale;

    return Container(
      color: Colors.white,
      child: Row(
        children: [
          // 왼쪽: 카메라 프리뷰
          Expanded(
            flex: 3,
            child: _buildCameraSection(scale),
          ),
          SizedBox(width: 20 * scale),
          // 오른쪽: 분석 결과 및 컨트롤
          Expanded(
            flex: 2,
            child: _buildControlSection(scale),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraSection(double scale) {
    return Container(
      margin: EdgeInsets.all(20 * scale),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(20 * scale),
        border: Border.all(
          color: _isRealtimeEnabled ? Colors.green : Colors.grey.shade400,
          width: _isRealtimeEnabled ? 3 : 2,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18 * scale),
        child: _errorMessage.isNotEmpty
            ? _buildErrorView(scale)
            : _isInitialized && _controller != null
                ? LayoutBuilder(
                    builder: (context, constraints) {
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // 카메라 프리뷰
                          CameraPreview(_controller!),
                          // 바운딩 박스 오버레이
                          if (_currentDetections.isNotEmpty)
                            CustomPaint(
                              painter: BoundingBoxPainter(
                                detections: _currentDetections,
                                previewWidth: constraints.maxWidth,
                                previewHeight: constraints.maxHeight,
                                imageWidth: _controller!.value.previewSize?.height.toInt() ?? 480,
                                imageHeight: _controller!.value.previewSize?.width.toInt() ?? 640,
                              ),
                            ),
                          // 치킨 미감지 시 메시지
                          if (_currentDetections.isEmpty &&
                              _analysisHistory.isNotEmpty &&
                              _analysisHistory.first.status == OvercookStatus.unknown)
                            Center(
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                    horizontal: 24 * scale, vertical: 12 * scale),
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.circular(12 * scale),
                                ),
                                child: Text(
                                  '❌ 치킨 객체 인식 실패',
                                  style: TextStyle(
                                    fontSize: 28 * scale,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.red.shade300,
                                  ),
                                ),
                              ),
                            ),
                          // 실시간 모드 표시 (상단 좌측)
                          if (_isRealtimeEnabled)
                            Positioned(
                              top: 10 * scale,
                              left: 10 * scale,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                    horizontal: 12 * scale, vertical: 6 * scale),
                                decoration: BoxDecoration(
                                  color: Colors.red.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(8 * scale),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.circle, color: Colors.white, size: 12 * scale),
                                    SizedBox(width: 6 * scale),
                                    Text(
                                      'LIVE',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 16 * scale,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          // FPS 표시 (상단 우측)
                          if (_isRealtimeEnabled)
                            Positioned(
                              top: 10 * scale,
                              right: 10 * scale,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                    horizontal: 12 * scale, vertical: 6 * scale),
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.circular(8 * scale),
                                ),
                                child: Text(
                                  '${_fps.toStringAsFixed(1)} FPS',
                                  style: TextStyle(
                                    color: Colors.greenAccent,
                                    fontSize: 14 * scale,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  )
                : _buildLoadingView(scale),
      ),
    );
  }

  Widget _buildErrorView(double scale) {
    return Container(
      color: Colors.grey.shade900,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.videocam_off, size: 80 * scale, color: Colors.red),
            SizedBox(height: 20 * scale),
            Text(
              _errorMessage,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 24 * scale,
                color: Colors.white,
              ),
            ),
            SizedBox(height: 30 * scale),
            ElevatedButton.icon(
              onPressed: _initializeCameras,
              icon: Icon(Icons.refresh, size: 24 * scale),
              label: Text('다시 시도', style: TextStyle(fontSize: 20 * scale)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue,
                padding:
                    EdgeInsets.symmetric(horizontal: 30 * scale, vertical: 15 * scale),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingView(double scale) {
    return Container(
      color: Colors.grey.shade900,
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
              strokeWidth: 3 * scale,
            ),
            SizedBox(height: 20 * scale),
            Text(
              '카메라 초기화 중...',
              style: TextStyle(
                fontSize: 24 * scale,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlSection(double scale) {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20 * scale),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 제목
          Text(
            '비전 AI - 오버쿡 판별',
            style: TextStyle(
              fontSize: 32 * scale,
              fontWeight: FontWeight.bold,
              color: Colors.black,
            ),
          ),
          SizedBox(height: 10 * scale),
          Row(
            children: [
              Icon(
                _isModelLoaded ? Icons.check_circle : Icons.info,
                color: _isModelLoaded ? Colors.green : Colors.orange,
                size: 20 * scale,
              ),
              SizedBox(width: 8 * scale),
              Text(
                '분석 방식: $_analysisMethod',
                style: TextStyle(
                  fontSize: 16 * scale,
                  color: Colors.grey.shade600,
                ),
              ),
            ],
          ),
          SizedBox(height: 30 * scale),

          // 카메라 선택
          if (_cameras.length > 1) ...[
            Text(
              '카메라 선택',
              style: TextStyle(
                fontSize: 22 * scale,
                fontWeight: FontWeight.bold,
              ),
            ),
            SizedBox(height: 10 * scale),
            DropdownButton<int>(
              value: _selectedCameraIndex,
              isExpanded: true,
              items: _cameras.asMap().entries.map((entry) {
                return DropdownMenuItem<int>(
                  value: entry.key,
                  child: Text(
                    '카메라 ${entry.key + 1}: ${entry.value.name}',
                    style: TextStyle(fontSize: 18 * scale),
                  ),
                );
              }).toList(),
              onChanged: (index) {
                if (index != null) {
                  _initializeCamera(index);
                }
              },
            ),
            SizedBox(height: 20 * scale),
          ],

          // 분석 결과 카드
          Container(
            padding: EdgeInsets.all(20 * scale),
            decoration: BoxDecoration(
              color: _resultColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(15 * scale),
              border: Border.all(color: _resultColor, width: 2),
            ),
            child: Column(
              children: [
                Text(
                  '분석 결과',
                  style: TextStyle(
                    fontSize: 20 * scale,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey.shade700,
                  ),
                ),
                SizedBox(height: 15 * scale),
                if (_isAnalyzing && !_isRealtimeEnabled)
                  CircularProgressIndicator(
                    valueColor: AlwaysStoppedAnimation<Color>(_resultColor),
                  )
                else
                  Text(
                    _analysisResult,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 26 * scale,
                      fontWeight: FontWeight.bold,
                      color: _resultColor,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(height: 20 * scale),

          // 실시간 감지 버튼 (메인)
          ElevatedButton.icon(
            onPressed: _isInitialized ? _toggleRealtimeDetection : null,
            icon: Icon(
              _isRealtimeEnabled ? Icons.stop_circle : Icons.play_circle_fill,
              size: 30 * scale,
            ),
            label: Text(
              _isRealtimeEnabled ? '실시간 감지 중지' : '실시간 감지 시작',
              style: TextStyle(fontSize: 24 * scale, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: _isRealtimeEnabled ? Colors.red : Colors.green,
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(vertical: 20 * scale),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15 * scale),
              ),
            ),
          ),
          SizedBox(height: 15 * scale),

          // 단일 촬영 분석 버튼
          ElevatedButton.icon(
            onPressed:
                _isInitialized && !_isAnalyzing && !_isRealtimeEnabled
                    ? _captureAndAnalyze
                    : null,
            icon: Icon(Icons.camera_alt, size: 26 * scale),
            label: Text(
              '1회 촬영 분석',
              style: TextStyle(fontSize: 20 * scale, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(vertical: 16 * scale),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(15 * scale),
              ),
            ),
          ),
          SizedBox(height: 30 * scale),

          // 분석 히스토리
          Text(
            '분석 히스토리',
            style: TextStyle(
              fontSize: 22 * scale,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 10 * scale),
          Container(
            height: 200 * scale,
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(10 * scale),
            ),
            child: _analysisHistory.isEmpty
                ? Center(
                    child: Text(
                      '분석 기록이 없습니다',
                      style: TextStyle(
                        fontSize: 18 * scale,
                        color: Colors.grey,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.all(10 * scale),
                    itemCount: _analysisHistory.length,
                    itemBuilder: (context, index) {
                      final result = _analysisHistory[index];
                      return Container(
                        margin: EdgeInsets.only(bottom: 8 * scale),
                        padding: EdgeInsets.all(10 * scale),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(8 * scale),
                          border: Border.all(
                              color: result.color.withValues(alpha: 0.5)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 12 * scale,
                              height: 12 * scale,
                              decoration: BoxDecoration(
                                color: result.color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            SizedBox(width: 10 * scale),
                            Expanded(
                              child: Text(
                                result.message.split('\n').first,
                                style: TextStyle(fontSize: 16 * scale),
                              ),
                            ),
                            Text(
                              result.timestamp,
                              style: TextStyle(
                                fontSize: 14 * scale,
                                color: Colors.grey,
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
}

/// 바운딩 박스를 카메라 프리뷰 위에 그리는 CustomPainter
class BoundingBoxPainter extends CustomPainter {
  final List<Detection> detections;
  final double previewWidth;
  final double previewHeight;
  final int imageWidth;
  final int imageHeight;

  BoundingBoxPainter({
    required this.detections,
    required this.previewWidth,
    required this.previewHeight,
    required this.imageWidth,
    required this.imageHeight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final detection in detections) {
      // 상태에 따른 색상
      final Color boxColor;
      switch (detection.status) {
        case OvercookStatus.normal:
          boxColor = Colors.green;
          break;
        case OvercookStatus.warning:
          boxColor = Colors.orange;
          break;
        case OvercookStatus.overcook:
          boxColor = Colors.red;
          break;
        case OvercookStatus.unknown:
          boxColor = Colors.grey;
          break;
      }

      // 원본 이미지 좌표 → 프리뷰 좌표로 변환
      final scaleX = size.width / imageWidth;
      final scaleY = size.height / imageHeight;

      final rect = Rect.fromLTRB(
        detection.box.left * scaleX,
        detection.box.top * scaleY,
        detection.box.right * scaleX,
        detection.box.bottom * scaleY,
      );

      // 바운딩 박스 그리기 (두꺼운 선)
      final boxPaint = Paint()
        ..color = boxColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0;
      canvas.drawRect(rect, boxPaint);

      // 반투명 채우기
      final fillPaint = Paint()
        ..color = boxColor.withValues(alpha: 0.1)
        ..style = PaintingStyle.fill;
      canvas.drawRect(rect, fillPaint);

      // 라벨 텍스트
      final labelText =
          '${detection.label} ${(detection.confidence * 100).toStringAsFixed(1)}%';
      final textPainter = TextPainter(
        text: TextSpan(
          text: labelText,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            shadows: [
              Shadow(color: Colors.black, blurRadius: 3),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();

      // 라벨 배경
      final labelBgRect = Rect.fromLTWH(
        rect.left,
        rect.top - textPainter.height - 8,
        textPainter.width + 16,
        textPainter.height + 8,
      );

      final bgPaint = Paint()
        ..color = boxColor.withValues(alpha: 0.85)
        ..style = PaintingStyle.fill;
      canvas.drawRRect(
        RRect.fromRectAndRadius(labelBgRect, const Radius.circular(6)),
        bgPaint,
      );

      // 라벨 텍스트 그리기
      textPainter.paint(
        canvas,
        Offset(rect.left + 8, rect.top - textPainter.height - 4),
      );
    }
  }

  @override
  bool shouldRepaint(covariant BoundingBoxPainter oldDelegate) {
    return oldDelegate.detections != detections;
  }
}
