/// 비전 서버 추론 결과 요약 (Bridge 중계서버에서 수신).
class DetectionSummary {
  final int raw;
  final int done;
  final int overcooked;
  final int total;
  final String? lastDetectionTime;
  final bool overcookedAlert;

  const DetectionSummary({
    this.raw = 0,
    this.done = 0,
    this.overcooked = 0,
    this.total = 0,
    this.lastDetectionTime,
    this.overcookedAlert = false,
  });

  factory DetectionSummary.fromJson(Map<String, dynamic> json) {
    return DetectionSummary(
      raw: json['raw'] as int? ?? 0,
      done: json['done'] as int? ?? 0,
      overcooked: json['overcooked'] as int? ?? 0,
      total: json['total'] as int? ?? 0,
      lastDetectionTime: json['last_detection_time'] as String?,
      overcookedAlert: json['overcooked_alert'] as bool? ?? false,
    );
  }

  bool get hasDetections => total > 0;
}
