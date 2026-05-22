import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

// 플랫폼별 import
import 'package:onnxruntime/onnxruntime.dart';

// TFLite는 Android에서만 사용
import 'package:tflite_flutter/tflite_flutter.dart' as tfl;

/// 비전 AI 서비스 - Windows(ONNX) + Android(TFLite) 듀얼 지원
class VisionAiService {
  static final VisionAiService instance = VisionAiService._internal();
  VisionAiService._internal();

  // ONNX Runtime (Windows용)
  OrtSession? _ortSession;
  OrtSessionOptions? _ortSessionOptions;

  // TFLite (Android용)
  tfl.Interpreter? _interpreter;

  bool _isModelLoaded = false;
  List<String> _labels = ['normal', 'warning', 'overcook'];
  String _modelType = 'none'; // 'yolo_onnx', 'yolo_tflite', 'none'
  String _inferenceEngine = 'none'; // 'onnx', 'tflite'

  // YOLO 설정
  static const int yoloInputSize = 640;
  static const double confidenceThreshold = 0.5;
  static const double iouThreshold = 0.4;

  bool get isModelLoaded => _isModelLoaded;
  String get modelType => _modelType;
  String get inferenceEngine => _inferenceEngine;

  /// 모델 초기화
  Future<bool> initialize() async {
    if (_isModelLoaded) return true;

    try {
      if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        // 데스크톱: ONNX Runtime 사용
        return await _initializeOnnx();
      } else {
        // 모바일: TFLite 사용
        return await _initializeTfLite();
      }
    } catch (e) {
      debugPrint('[VisionAI] 모델 초기화 실패: $e');
      _modelType = 'none';
      _inferenceEngine = 'none';
      return false;
    }
  }

  /// ONNX Runtime 초기화 (Windows/Desktop)
  Future<bool> _initializeOnnx() async {
    try {
      // ONNX 모델 파일 확인
      final onnxPath = await _getModelPath('overcook_yolo.onnx');
      if (onnxPath != null && await File(onnxPath).exists()) {
        // OrtEnv 초기화
        OrtEnv.instance.init();
        debugPrint('[VisionAI] ONNX Runtime 버전: ${OrtEnv.version}');

        // 세션 옵션 설정
        _ortSessionOptions = OrtSessionOptions();
        _ortSessionOptions!.setIntraOpNumThreads(4);
        _ortSessionOptions!.setSessionGraphOptimizationLevel(
            GraphOptimizationLevel.ortEnableAll);

        // 세션 생성 (fromBuffer로 Windows 경로 인코딩 이슈 회피)
        final modelBytes = await File(onnxPath).readAsBytes();
        _ortSession = OrtSession.fromBuffer(
            modelBytes, _ortSessionOptions!);

        _isModelLoaded = true;
        _modelType = 'yolo_onnx';
        _inferenceEngine = 'onnx';

        debugPrint('[VisionAI] ONNX YOLO 모델 로드 성공');
        debugPrint('[VisionAI] 입력: ${_ortSession!.inputNames}');
        debugPrint('[VisionAI] 출력: ${_ortSession!.outputNames}');

        await _loadLabels();
        return true;
      }

      debugPrint('[VisionAI] ONNX 모델 파일이 없습니다.');
      _modelType = 'none';
      _inferenceEngine = 'none';
      return false;
    } catch (e) {
      debugPrint('[VisionAI] ONNX 초기화 실패: $e');
      _modelType = 'none';
      _inferenceEngine = 'none';
      return false;
    }
  }

  /// TFLite 초기화 (Android/모바일)
  Future<bool> _initializeTfLite() async {
    try {
      final yoloPath = await _getModelPath('overcook_yolo.tflite');
      if (yoloPath != null && await File(yoloPath).exists()) {
        _interpreter = await tfl.Interpreter.fromFile(File(yoloPath));
        _isModelLoaded = true;
        _modelType = 'yolo_tflite';
        _inferenceEngine = 'tflite';
        debugPrint('[VisionAI] TFLite YOLO 모델 로드 성공: $yoloPath');
        await _loadLabels();
        return true;
      }

      debugPrint('[VisionAI] TFLite YOLO 모델 파일이 없습니다.');
      _modelType = 'none';
      _inferenceEngine = 'none';
      return false;
    } catch (e) {
      debugPrint('[VisionAI] TFLite 초기화 실패: $e');
      _modelType = 'none';
      _inferenceEngine = 'none';
      return false;
    }
  }

  /// 모델 경로 가져오기 (항상 assets에서 최신 모델을 복사)
  Future<String?> _getModelPath(String modelName) async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final modelFile = File('${appDir.path}/$modelName');

      // 항상 assets에서 최신 모델로 덮어쓰기 (모델 업데이트 반영)
      try {
        final data = await rootBundle.load('assets/models/$modelName');
        await modelFile.writeAsBytes(data.buffer.asUint8List(), flush: true);
        debugPrint('[VisionAI] 모델 파일 복사 완료: $modelName (${data.lengthInBytes} bytes)');
      } catch (e) {
        // assets에 없으면 기존 파일 사용 시도
        if (!await modelFile.exists()) {
          debugPrint('[VisionAI] assets에 모델 파일이 없습니다: $modelName');
          return null;
        }
        debugPrint('[VisionAI] assets에서 복사 실패, 기존 파일 사용: $modelName');
      }

      return modelFile.path;
    } catch (e) {
      debugPrint('[VisionAI] 모델 경로 가져오기 실패: $e');
      return null;
    }
  }

  /// 라벨 파일 로드
  Future<void> _loadLabels() async {
    try {
      final labelsData = await rootBundle.loadString('assets/models/labels.txt');
      _labels = labelsData.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      debugPrint('[VisionAI] 라벨 로드 완료: $_labels');
    } catch (e) {
      debugPrint('[VisionAI] 라벨 파일 로드 실패, 기본 라벨 사용: $e');
      _labels = ['normal', 'warning', 'overcook'];
    }
  }

  /// 이미지 분석
  Future<OvercookAnalysisResult> analyzeImage(Uint8List imageBytes) async {
    final DateTime now = DateTime.now();
    final String timeStr = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

    try {
      if (!_isModelLoaded) {
        return OvercookAnalysisResult(
          status: OvercookStatus.unknown,
          confidence: 0.0,
          message: '⚠️ AI 모델이 로드되지 않았습니다',
          color: Colors.grey,
          timestamp: timeStr,
          detections: [],
        );
      }

      if (_modelType == 'yolo_onnx') {
        return await _analyzeWithOnnxYolo(imageBytes, timeStr);
      } else if (_modelType == 'yolo_tflite') {
        return await _analyzeWithTfLiteYolo(imageBytes, timeStr);
      }

      return OvercookAnalysisResult(
        status: OvercookStatus.unknown,
        confidence: 0.0,
        message: '⚠️ YOLO 모델이 로드되지 않았습니다',
        color: Colors.grey,
        timestamp: timeStr,
        detections: [],
      );
    } catch (e) {
      debugPrint('[VisionAI] 분석 오류: $e');
      return OvercookAnalysisResult(
        status: OvercookStatus.unknown,
        confidence: 0.0,
        message: '분석 오류: $e',
        color: Colors.grey,
        timestamp: timeStr,
        detections: [],
      );
    }
  }

  /// ONNX Runtime으로 YOLO 추론 (Windows용)
  Future<OvercookAnalysisResult> _analyzeWithOnnxYolo(Uint8List imageBytes, String timeStr) async {
    try {
      final image = img.decodeImage(imageBytes);
      if (image == null) throw Exception('이미지 디코딩 실패');

      final origWidth = image.width;
      final origHeight = image.height;

      // 이미지 리사이즈
      final resizedImage = img.copyResize(image, width: yoloInputSize, height: yoloInputSize);

      // ONNX 입력: BCHW 형식 [1, 3, 640, 640] Float32
      final inputData = Float32List(1 * 3 * yoloInputSize * yoloInputSize);
      int idx = 0;
      for (int c = 0; c < 3; c++) {
        for (int y = 0; y < yoloInputSize; y++) {
          for (int x = 0; x < yoloInputSize; x++) {
            final pixel = resizedImage.getPixel(x, y);
            switch (c) {
              case 0:
                inputData[idx] = pixel.r / 255.0;
                break;
              case 1:
                inputData[idx] = pixel.g / 255.0;
                break;
              case 2:
                inputData[idx] = pixel.b / 255.0;
                break;
            }
            idx++;
          }
        }
      }

      // OrtValue 텐서 생성
      final inputTensor = OrtValueTensor.createTensorWithDataList(
        inputData,
        [1, 3, yoloInputSize, yoloInputSize],
      );

      // 추론 실행
      final runOptions = OrtRunOptions();
      final inputName = _ortSession!.inputNames.first;
      final outputs = _ortSession!.run(
        runOptions,
        {inputName: inputTensor},
      );

      // 출력 파싱 [1, 7, 8400]
      final outputTensor = outputs.first as OrtValueTensor;
      final outputData = outputTensor.value as List;

      // YOLO 분류 결과 파싱 (클래스/신뢰도만 사용)
      final yoloDetections = _parseOnnxYoloOutput(outputData, origWidth, origHeight);

      // 리소스 해제
      inputTensor.release();
      runOptions.release();
      for (final o in outputs) {
        o?.release();
      }

      if (yoloDetections.isEmpty) {
        return OvercookAnalysisResult(
          status: OvercookStatus.unknown,
          confidence: 0.0,
          message: '❌ 치킨 객체 인식 실패',
          color: Colors.red.shade300,
          timestamp: timeStr,
          detections: [],
        );
      }

      // 가장 높은 신뢰도의 분류 결과
      yoloDetections.sort((a, b) => b.confidence.compareTo(a.confidence));
      final bestClassification = yoloDetections.first;

      // 색상 기반으로 실제 치킨 영역 찾기 (정밀 바운딩 박스)
      final chickenBoxes = _findChickenRegions(image);

      List<Detection> finalDetections;
      if (chickenBoxes.isNotEmpty) {
        // 색상 분석으로 찾은 치킨 영역에 YOLO 분류 결과 적용
        finalDetections = chickenBoxes.map((box) => Detection(
          status: bestClassification.status,
          confidence: bestClassification.confidence,
          box: box,
          label: bestClassification.label,
        )).toList();
        debugPrint('[VisionAI] 치킨 영역 ${chickenBoxes.length}개 감지 (${bestClassification.label} ${(bestClassification.confidence * 100).toStringAsFixed(1)}%)');
        for (final d in finalDetections) {
          debugPrint('[VisionAI]   box=(${d.box.left.toInt()},${d.box.top.toInt()},${d.box.right.toInt()},${d.box.bottom.toInt()})');
        }
      } else {
        // 색상 분석 실패 시 YOLO 박스 중 전체 이미지를 감싸지 않는 것만 사용
        final validYoloBoxes = yoloDetections.where((d) {
          final boxArea = d.box.width * d.box.height;
          final imageArea = origWidth.toDouble() * origHeight.toDouble();
          return boxArea / imageArea < 0.85; // 85% 미만만 유효
        }).toList();

        if (validYoloBoxes.isNotEmpty) {
          finalDetections = validYoloBoxes;
          debugPrint('[VisionAI] 색상 분석 실패, 유효한 YOLO 박스 ${validYoloBoxes.length}개 사용');
        } else {
          // YOLO 박스도 전체 이미지이면 분류 결과만 표시 (바운딩 박스 없음)
          finalDetections = [];
          debugPrint('[VisionAI] 치킨 영역 특정 불가 (분류: ${bestClassification.label} ${(bestClassification.confidence * 100).toStringAsFixed(1)}%)');
        }
      }

      return OvercookAnalysisResult(
        status: bestClassification.status,
        confidence: bestClassification.confidence,
        message: _getStatusMessage(bestClassification.status, bestClassification.confidence),
        color: _getStatusColor(bestClassification.status),
        timestamp: timeStr,
        detections: finalDetections,
      );
    } catch (e) {
      debugPrint('[VisionAI] ONNX YOLO 추론 오류: $e');
      return OvercookAnalysisResult(
        status: OvercookStatus.unknown,
        confidence: 0.0,
        message: '❌ ONNX 추론 오류: $e',
        color: Colors.red.shade300,
        timestamp: timeStr,
        detections: [],
      );
    }
  }

  /// 색상 기반으로 치킨 영역을 찾아 바운딩 박스 리스트 반환
  /// 치킨: 갈색/금색/주황 (따뜻한 색상), 배경: 메탈/회색/검정
  List<Rect> _findChickenRegions(img.Image image) {
    try {
      final origW = image.width;
      final origH = image.height;

      // 성능을 위해 축소된 이미지 사용 (그리드 기반)
      const gridSize = 40; // 40x40 그리드
      final cellW = origW / gridSize;
      final cellH = origH / gridSize;

      // 각 그리드 셀이 치킨인지 판별
      final grid = List.generate(gridSize, (_) => List.filled(gridSize, false));

      for (int gy = 0; gy < gridSize; gy++) {
        for (int gx = 0; gx < gridSize; gx++) {
          // 셀 중심 픽셀 및 주변 4개 샘플링
          int chickenPixels = 0;
          int totalSamples = 0;

          for (int sy = 0; sy < 3; sy++) {
            for (int sx = 0; sx < 3; sx++) {
              final px = (gx * cellW + cellW * sx / 3).toInt().clamp(0, origW - 1);
              final py = (gy * cellH + cellH * sy / 3).toInt().clamp(0, origH - 1);

              final pixel = image.getPixel(px, py);
              final r = pixel.r.toDouble();
              final g = pixel.g.toDouble();
              final b = pixel.b.toDouble();

              if (_isChickenColor(r, g, b)) {
                chickenPixels++;
              }
              totalSamples++;
            }
          }

          // 50% 이상이 치킨 색상이면 치킨 셀로 판별
          grid[gy][gx] = chickenPixels > totalSamples * 0.5;
        }
      }

      // 가장자리 1셀 마진 제거
      for (int gy = 0; gy < gridSize; gy++) {
        grid[gy][0] = false;
        grid[gy][gridSize - 1] = false;
      }
      for (int gx = 0; gx < gridSize; gx++) {
        grid[0][gx] = false;
        grid[gridSize - 1][gx] = false;
      }

      // Connected Component Labeling (BFS)
      final labels = List.generate(gridSize, (_) => List.filled(gridSize, 0));
      int labelCount = 0;
      final componentSizes = <int, int>{}; // label -> size

      for (int gy = 0; gy < gridSize; gy++) {
        for (int gx = 0; gx < gridSize; gx++) {
          if (grid[gy][gx] && labels[gy][gx] == 0) {
            labelCount++;
            int size = 0;
            final queue = <List<int>>[];
            queue.add([gy, gx]);
            labels[gy][gx] = labelCount;

            while (queue.isNotEmpty) {
              final cell = queue.removeAt(0);
              size++;
              final cy = cell[0];
              final cx = cell[1];

              // 4방향 탐색
              for (final dir in [[-1, 0], [1, 0], [0, -1], [0, 1]]) {
                final ny = cy + dir[0];
                final nx = cx + dir[1];
                if (ny >= 0 && ny < gridSize && nx >= 0 && nx < gridSize &&
                    grid[ny][nx] && labels[ny][nx] == 0) {
                  labels[ny][nx] = labelCount;
                  queue.add([ny, nx]);
                }
              }
            }
            componentSizes[labelCount] = size;
          }
        }
      }

      if (componentSizes.isEmpty) return [];

      // 최소 크기 필터 (전체 그리드의 3% 이상)
      final minSize = (gridSize * gridSize * 0.03).toInt();

      // 각 컴포넌트의 바운딩 박스 계산
      final boxes = <Rect>[];
      for (final entry in componentSizes.entries) {
        if (entry.value < minSize) continue;

        int minX = gridSize, minY = gridSize, maxX = 0, maxY = 0;
        for (int gy = 0; gy < gridSize; gy++) {
          for (int gx = 0; gx < gridSize; gx++) {
            if (labels[gy][gx] == entry.key) {
              if (gx < minX) minX = gx;
              if (gy < minY) minY = gy;
              if (gx > maxX) maxX = gx;
              if (gy > maxY) maxY = gy;
            }
          }
        }

        // 그리드 좌표 → 원본 이미지 좌표
        final boxLeft = (minX * cellW).clamp(0.0, origW.toDouble());
        final boxTop = (minY * cellH).clamp(0.0, origH.toDouble());
        final boxRight = ((maxX + 1) * cellW).clamp(0.0, origW.toDouble());
        final boxBottom = ((maxY + 1) * cellH).clamp(0.0, origH.toDouble());

        // 바운딩 박스가 이미지의 90% 이상이면 제외 (전체 이미지 감싸는 거 방지)
        final boxArea = (boxRight - boxLeft) * (boxBottom - boxTop);
        final imageArea = origW.toDouble() * origH.toDouble();
        if (boxArea / imageArea > 0.90) continue;

        boxes.add(Rect.fromLTRB(boxLeft, boxTop, boxRight, boxBottom));
      }

      // 크기 순으로 정렬 (큰 것부터)
      boxes.sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));

      // 최대 5개까지만
      return boxes.take(5).toList();
    } catch (e) {
      debugPrint('[VisionAI] 치킨 영역 감지 오류: $e');
      return [];
    }
  }

  /// RGB 값이 치킨 색상인지 판별
  bool _isChickenColor(double r, double g, double b) {
    // 너무 어두우면 배경 (검정/그림자)
    if (r < 40 && g < 40 && b < 40) return false;

    // 너무 밝으면 배경 (하얀 조명 반사)
    if (r > 240 && g > 240 && b > 240) return false;

    // 회색 계열은 배경 (메탈 프라이어)
    final maxC = [r, g, b].reduce((a, b) => a > b ? a : b);
    final minC = [r, g, b].reduce((a, b) => a < b ? a : b);
    final saturation = maxC > 0 ? (maxC - minC) / maxC : 0;
    if (saturation < 0.15 && maxC > 50) return false; // 채도 낮은 회색

    // 파란색 계열은 배경
    if (b > r && b > g) return false;

    // 치킨 색상 조건:
    // 1. 따뜻한 색 (R > G > B 또는 R > B)
    // 2. 적절한 채도
    // 갈색/금색: R이 가장 크고, G가 중간, B가 가장 작음
    if (r > g && r > b && g > b * 0.8) {
      // 채도가 어느 정도 있어야 함
      if (saturation > 0.15) return true;
    }

    // 주황/노란 치킨
    if (r > 100 && g > 80 && b < g && r > b * 1.3) {
      return true;
    }

    // 어두운 갈색 (오버쿡)
    if (r > 50 && r > g * 1.1 && g > b && saturation > 0.2) {
      return true;
    }

    return false;
  }

  /// ONNX YOLO 출력 파싱 [1, 7, 8400]
  List<Detection> _parseOnnxYoloOutput(List outputData, int origWidth, int origHeight) {
    final detections = <Detection>[];

    try {
      // YOLOv8 ONNX 출력: [1, 7, 8400]
      // outputData[0] = [7][8400]
      // 행 0-3: cx, cy, w, h
      // 행 4-6: class probabilities (normal, warning, overcook)
      final data = outputData[0]; // [7][8400]
      final numChannels = (data as List).length; // 7
      final numDetections = (data[0] as List).length; // 8400

      final numClasses = numChannels - 4; // 3

      for (int i = 0; i < numDetections; i++) {
        final cx = (data[0][i] as num).toDouble();
        final cy = (data[1][i] as num).toDouble();
        final w = (data[2][i] as num).toDouble();
        final h = (data[3][i] as num).toDouble();

        // 클래스 확률 확인
        double maxProb = 0;
        int maxClass = 0;
        for (int c = 0; c < numClasses && c < _labels.length; c++) {
          final prob = (data[4 + c][i] as num).toDouble();
          if (prob > maxProb) {
            maxProb = prob;
            maxClass = c;
          }
        }

        if (maxProb > confidenceThreshold) {
          // 좌표를 원본 이미지 크기로 변환
          final scaleX = origWidth / yoloInputSize;
          final scaleY = origHeight / yoloInputSize;

          detections.add(Detection(
            status: _indexToStatus(maxClass),
            confidence: maxProb,
            box: Rect.fromCenter(
              center: Offset(cx * scaleX, cy * scaleY),
              width: w * scaleX,
              height: h * scaleY,
            ),
            label: maxClass < _labels.length ? _labels[maxClass] : 'unknown',
          ));
        }
      }

      return _nonMaxSuppression(detections);
    } catch (e) {
      debugPrint('[VisionAI] ONNX 출력 파싱 오류: $e');
      return [];
    }
  }

  /// TFLite YOLO 분석 (Android용)
  Future<OvercookAnalysisResult> _analyzeWithTfLiteYolo(Uint8List imageBytes, String timeStr) async {
    try {
      final image = img.decodeImage(imageBytes);
      if (image == null) throw Exception('이미지 디코딩 실패');

      // 이미지 리사이즈
      final resizedImage = img.copyResize(image, width: yoloInputSize, height: yoloInputSize);

      // 입력 텐서 준비 (TFLite YOLO: BHWC [1, 640, 640, 3])
      final input = List.generate(
        1,
        (_) => List.generate(
          yoloInputSize,
          (y) => List.generate(
            yoloInputSize,
            (x) {
              final pixel = resizedImage.getPixel(x, y);
              return [pixel.r / 255.0, pixel.g / 255.0, pixel.b / 255.0];
            },
          ),
        ),
      );

      // 출력 텐서
      final outputShape = _interpreter!.getOutputTensor(0).shape;
      debugPrint('[VisionAI] TFLite YOLO 출력 shape: $outputShape');

      final output = List.generate(
        outputShape[0],
        (_) => List.generate(
          outputShape[1],
          (_) => List.filled(outputShape[2], 0.0),
        ),
      );

      // 추론 실행
      _interpreter!.run(input, output);

      // 결과 파싱
      final detections = _parseTfLiteYoloOutput(output, image.width, image.height);

      if (detections.isEmpty) {
        return OvercookAnalysisResult(
          status: OvercookStatus.unknown,
          confidence: 0.0,
          message: '❌ 치킨 객체 인식 실패',
          color: Colors.red.shade300,
          timestamp: timeStr,
          detections: [],
        );
      }

      detections.sort((a, b) => b.confidence.compareTo(a.confidence));
      final bestDetection = detections.first;

      return OvercookAnalysisResult(
        status: bestDetection.status,
        confidence: bestDetection.confidence,
        message: _getStatusMessage(bestDetection.status, bestDetection.confidence),
        color: _getStatusColor(bestDetection.status),
        timestamp: timeStr,
        detections: detections,
      );
    } catch (e) {
      debugPrint('[VisionAI] TFLite YOLO 추론 오류: $e');
      return OvercookAnalysisResult(
        status: OvercookStatus.unknown,
        confidence: 0.0,
        message: '❌ TFLite 추론 오류: $e',
        color: Colors.red.shade300,
        timestamp: timeStr,
        detections: [],
      );
    }
  }

  /// TFLite YOLO 출력 파싱
  List<Detection> _parseTfLiteYoloOutput(List<List<List<double>>> output, int origWidth, int origHeight) {
    final detections = <Detection>[];

    try {
      // YOLOv8 TFLite 출력: [1, 7, 8400]
      final numDetections = output[0][0].length;
      final numClasses = output[0].length - 4;

      for (int i = 0; i < numDetections; i++) {
        final x = output[0][0][i];
        final y = output[0][1][i];
        final w = output[0][2][i];
        final h = output[0][3][i];

        double maxProb = 0;
        int maxClass = 0;
        for (int c = 0; c < numClasses && c < _labels.length; c++) {
          final prob = output[0][4 + c][i];
          if (prob > maxProb) {
            maxProb = prob;
            maxClass = c;
          }
        }

        if (maxProb > confidenceThreshold) {
          detections.add(Detection(
            status: _indexToStatus(maxClass),
            confidence: maxProb,
            box: Rect.fromCenter(
              center: Offset(x * origWidth / yoloInputSize, y * origHeight / yoloInputSize),
              width: w * origWidth / yoloInputSize,
              height: h * origHeight / yoloInputSize,
            ),
            label: _labels[maxClass],
          ));
        }
      }

      return _nonMaxSuppression(detections);
    } catch (e) {
      debugPrint('[VisionAI] TFLite YOLO 파싱 오류: $e');
      return [];
    }
  }

  /// Non-Maximum Suppression
  List<Detection> _nonMaxSuppression(List<Detection> detections) {
    if (detections.isEmpty) return [];

    detections.sort((a, b) => b.confidence.compareTo(a.confidence));
    final selected = <Detection>[];

    while (detections.isNotEmpty) {
      final best = detections.removeAt(0);
      selected.add(best);

      detections.removeWhere((d) => _calculateIoU(best.box, d.box) > iouThreshold);
    }

    return selected;
  }

  double _calculateIoU(Rect a, Rect b) {
    final intersection = a.intersect(b);
    if (intersection.isEmpty) return 0;

    final intersectionArea = intersection.width * intersection.height;
    final unionArea = a.width * a.height + b.width * b.height - intersectionArea;

    return intersectionArea / unionArea;
  }

  OvercookStatus _indexToStatus(int index) {
    switch (index) {
      case 0:
        return OvercookStatus.normal;
      case 1:
        return OvercookStatus.warning;
      case 2:
        return OvercookStatus.overcook;
      default:
        return OvercookStatus.unknown;
    }
  }

  String _getStatusMessage(OvercookStatus status, double confidence) {
    final confidencePercent = (confidence * 100).toStringAsFixed(1);
    switch (status) {
      case OvercookStatus.normal:
        return '🟢 정상 (적정 조리)\n신뢰도: $confidencePercent%';
      case OvercookStatus.warning:
        return '🟡 주의 필요\n신뢰도: $confidencePercent%';
      case OvercookStatus.overcook:
        return '🔴 오버쿡 (과조리)\n신뢰도: $confidencePercent%';
      case OvercookStatus.unknown:
        return '❌ 치킨 객체 인식 실패';
    }
  }

  Color _getStatusColor(OvercookStatus status) {
    switch (status) {
      case OvercookStatus.normal:
        return Colors.green;
      case OvercookStatus.warning:
        return Colors.orange;
      case OvercookStatus.overcook:
        return Colors.red;
      case OvercookStatus.unknown:
        return Colors.grey;
    }
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;

    _ortSession?.release();
    _ortSession = null;

    _ortSessionOptions?.release();
    _ortSessionOptions = null;

    _isModelLoaded = false;
  }
}

/// 분석 결과 모델
class OvercookAnalysisResult {
  final OvercookStatus status;
  final double confidence;
  final String message;
  final Color color;
  final String timestamp;
  final List<Detection> detections;

  OvercookAnalysisResult({
    required this.status,
    required this.confidence,
    required this.message,
    required this.color,
    required this.timestamp,
    required this.detections,
  });
}

/// 탐지 결과 (YOLO용)
class Detection {
  final OvercookStatus status;
  final double confidence;
  final Rect box;
  final String label;

  Detection({
    required this.status,
    required this.confidence,
    required this.box,
    required this.label,
  });
}

enum OvercookStatus {
  normal,
  warning,
  overcook,
  unknown,
}
