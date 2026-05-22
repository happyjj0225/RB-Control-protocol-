import 'dart:typed_data';

/// 로봇 피드백 바이너리 데이터 구조체
/// Python의 numpy dtype 구조를 Dart로 변환
class RobotFeedbackData {
  // 헤더
  final int len; // uint16 (2 bytes)
  final List<int> reserve; // byte[6] (6 bytes)
  
  // 디지털 I/O
  final int digitalInputs; // uint64 (8 bytes)
  final int digitalOutputs; // uint64 (8 bytes)
  
  // 로봇 상태
  final int robotMode; // uint64 (8 bytes) - 주요 필드
  final int timeStamp; // uint64 (8 bytes)
  final int runTime; // uint64 (8 bytes)
  final int testValue; // uint64 (8 bytes)
  final List<int> reserve2; // byte[8] (8 bytes)
  
  // 속도 및 상태
  final double speedScaling; // float64 (8 bytes)
  final List<int> reserve3; // byte[16] (16 bytes)
  final double vRobot; // float64 (8 bytes)
  final double iRobot; // float64 (8 bytes)
  final double programState; // float64 (8 bytes)
  final int safetyOIn; // uint16 (2 bytes)
  final int safetyOOut; // uint16 (2 bytes)
  final List<int> reserve4; // byte[76] (76 bytes)
  
  // 관절 정보 (각 6개)
  final List<double> qTarget; // float64[6] (48 bytes)
  final List<double> qDTarget; // float64[6] (48 bytes)
  final List<double> qDDTarget; // float64[6] (48 bytes)
  final List<double> iTarget; // float64[6] (48 bytes)
  final List<double> mTarget; // float64[6] (48 bytes)
  final List<double> qActual; // float64[6] (48 bytes) - 실제 관절 각도
  final List<double> qDActual; // float64[6] (48 bytes)
  final List<double> iActual; // float64[6] (48 bytes)
  
  // TCP 정보
  final List<double> actualTCPForce; // float64[6] (48 bytes)
  final List<double> toolVectorActual; // float64[6] (48 bytes) - 실제 TCP 위치
  final List<double> tcpSpeedActual; // float64[6] (48 bytes) - 실제 TCP 속도
  final List<double> tcpForce; // float64[6] (48 bytes)
  final List<double> toolVectorTarget; // float64[6] (48 bytes)
  final List<double> tcpSpeedTarget; // float64[6] (48 bytes)
  
  // 모터 및 관절 모드
  final List<double> motorTemperatures; // float64[6] (48 bytes)
  final List<double> jointModes; // float64[6] (48 bytes)
  final List<double> vActual; // float64[6] (48 bytes)
  
  // 그리퍼 및 상태
  final List<int> handType; // byte[4] (4 bytes)
  final int user; // byte (1 byte)
  final int tool; // byte (1 byte)
  final int runQueuedCmd; // byte (1 byte)
  final int pauseCmdFlag; // byte (1 byte)
  final int velocityRatio; // byte (1 byte)
  final int accelerationRatio; // byte (1 byte)
  final int reserve5; // byte (1 byte)
  final int xyzVelocityRatio; // byte (1 byte)
  final int rVelocityRatio; // byte (1 byte)
  final int xyzAccelerationRatio; // byte (1 byte)
  final int rAccelerationRatio; // byte (1 byte)
  final List<int> reserve6; // byte[2] (2 bytes)
  
  // 상태 플래그
  final int brakeStatus; // byte (1 byte)
  final int enableStatus; // byte (1 byte)
  final int dragStatus; // byte (1 byte)
  final int runningStatus; // byte (1 byte)
  final int errorStatus; // byte (1 byte)
  final int jogStatusCR; // byte (1 byte)
  final int crRobotType; // byte (1 byte)
  final int dragButtonSignal; // byte (1 byte)
  final int enableButtonSignal; // byte (1 byte)
  final int recordButtonSignal; // byte (1 byte)
  final int reappearButtonSignal; // byte (1 byte)
  final int jawButtonSignal; // byte (1 byte)
  final int sixForceOnline; // byte (1 byte)
  final int collisionState; // byte (1 byte)
  final int armApproachState; // byte (1 byte)
  final int j4ApproachState; // byte (1 byte)
  final int j5ApproachState; // byte (1 byte)
  final int j6ApproachState; // byte (1 byte)
  final List<int> reserve7; // byte[61] (61 bytes)
  
  // 추가 정보
  final double vibrationDisZ; // float64 (8 bytes)
  final int currentCommandId; // uint64 (8 bytes)
  final List<double> mActual; // float64[6] (48 bytes)
  final double load; // float64 (8 bytes)
  final double centerX; // float64 (8 bytes)
  final double centerY; // float64 (8 bytes)
  final double centerZ; // float64 (8 bytes)
  final List<double> userValue; // float64[6] (48 bytes)
  final List<double> toolValue; // float64[6] (48 bytes)
  final List<int> reserve8; // byte[8] (8 bytes)
  final List<double> sixForceValue; // float64[6] (48 bytes)
  final List<double> targetQuaternion; // float64[4] (32 bytes)
  final List<double> actualQuaternion; // float64[4] (32 bytes)
  final int autoManualMode; // uint16 (2 bytes)
  final int exportStatus; // uint16 (2 bytes)
  final int safetyState; // byte (1 byte)
  final List<int> reserve9; // byte[19] (19 bytes)

  RobotFeedbackData({
    required this.len,
    required this.reserve,
    required this.digitalInputs,
    required this.digitalOutputs,
    required this.robotMode,
    required this.timeStamp,
    required this.runTime,
    required this.testValue,
    required this.reserve2,
    required this.speedScaling,
    required this.reserve3,
    required this.vRobot,
    required this.iRobot,
    required this.programState,
    required this.safetyOIn,
    required this.safetyOOut,
    required this.reserve4,
    required this.qTarget,
    required this.qDTarget,
    required this.qDDTarget,
    required this.iTarget,
    required this.mTarget,
    required this.qActual,
    required this.qDActual,
    required this.iActual,
    required this.actualTCPForce,
    required this.toolVectorActual,
    required this.tcpSpeedActual,
    required this.tcpForce,
    required this.toolVectorTarget,
    required this.tcpSpeedTarget,
    required this.motorTemperatures,
    required this.jointModes,
    required this.vActual,
    required this.handType,
    required this.user,
    required this.tool,
    required this.runQueuedCmd,
    required this.pauseCmdFlag,
    required this.velocityRatio,
    required this.accelerationRatio,
    required this.reserve5,
    required this.xyzVelocityRatio,
    required this.rVelocityRatio,
    required this.xyzAccelerationRatio,
    required this.rAccelerationRatio,
    required this.reserve6,
    required this.brakeStatus,
    required this.enableStatus,
    required this.dragStatus,
    required this.runningStatus,
    required this.errorStatus,
    required this.jogStatusCR,
    required this.crRobotType,
    required this.dragButtonSignal,
    required this.enableButtonSignal,
    required this.recordButtonSignal,
    required this.reappearButtonSignal,
    required this.jawButtonSignal,
    required this.sixForceOnline,
    required this.collisionState,
    required this.armApproachState,
    required this.j4ApproachState,
    required this.j5ApproachState,
    required this.j6ApproachState,
    required this.reserve7,
    required this.vibrationDisZ,
    required this.currentCommandId,
    required this.mActual,
    required this.load,
    required this.centerX,
    required this.centerY,
    required this.centerZ,
    required this.userValue,
    required this.toolValue,
    required this.reserve8,
    required this.sixForceValue,
    required this.targetQuaternion,
    required this.actualQuaternion,
    required this.autoManualMode,
    required this.exportStatus,
    required this.safetyState,
    required this.reserve9,
  });

  /// 로봇 모드 텍스트 변환
  String get robotModeText {
    const robotModes = {
      1: "초기화",
      2: "브레이크 열림",
      3: "전원 끄기",
      4: "비활성화",
      5: "활성화",
      6: "직접교시 모드",
      7: "실행 모드",
      8: "싱글 모션",
      9: "에러 감지",
      10: "일시정지",
      11: "충돌 감지",
    };
    // 로봇 보드 1-11만 반환, 그 외에는 빈 문자열 (이전 값 유지)
    if (robotMode >= 1 && robotMode <= 11) {
      return robotModes[robotMode] ?? "";
    }
    return ""; // 유효하지 않은 robotMode는 빈 문자열 반환
  }

  /// ProgramState 값 (Script running status)
  /// 1.0 = Running, 0.0 = Not running
  double get scriptRunningStatus => programState;

  /// 스크립트가 실행 중인지 여부 (ProgramState 기반)
  bool get isScriptRunning => programState == 1.0;

  /// RunTime을 시간 형식으로 변환 (로봇 부팅 후 경과 시간)
  /// runTime은 초 단위 (uint64)
  String get runTimeFormatted {
    final seconds = runTime;
    final days = seconds ~/ 86400;
    final hours = (seconds % 86400) ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    
    if (days > 0) {
      return '${days}일 ${hours}시간 ${minutes}분 ${secs}초';
    } else if (hours > 0) {
      return '${hours}시간 ${minutes}분 ${secs}초';
    } else if (minutes > 0) {
      return '${minutes}분 ${secs}초';
    } else {
      return '${secs}초';
    }
  }

  /// 바이너리 데이터에서 파싱
  static RobotFeedbackData? fromBytes(List<int> bytes) {
    if (bytes.length < 1440) {
      return null; // 데이터 크기가 부족
    }

    final data = bytes.sublist(0, 1440);
    final uint8List = Uint8List.fromList(data);
    final byteData = uint8List.buffer.asByteData();

    int offset = 0;

    // len (uint16, 2 bytes)
    final len = byteData.getUint16(offset, Endian.little);
    offset += 2;

    // reserve (byte[6], 6 bytes)
    final reserve = List<int>.generate(6, (i) => byteData.getUint8(offset + i));
    offset += 6;

    // digitalInputs (uint64, 8 bytes)
    final digitalInputs = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // digitalOutputs (uint64, 8 bytes)
    final digitalOutputs = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // robotMode (uint64, 8 bytes) - 고정 오프셋 24에서 읽음 (0024-0031)
    final robotMode = byteData.getUint64(24, Endian.little);
    offset += 8; // 다른 필드 파싱을 위해 오프셋은 유지

    // timeStamp (uint64, 8 bytes)
    final timeStamp = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // runTime (uint64, 8 bytes)
    final runTime = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // testValue (uint64, 8 bytes)
    final testValue = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // reserve2 (byte[8], 8 bytes)
    final reserve2 = List<int>.generate(8, (i) => byteData.getUint8(offset + i));
    offset += 8;

    // speedScaling (float64, 8 bytes)
    final speedScaling = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // reserve3 (byte[16], 16 bytes)
    final reserve3 = List<int>.generate(16, (i) => byteData.getUint8(offset + i));
    offset += 16;

    // vRobot (float64, 8 bytes)
    final vRobot = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // iRobot (float64, 8 bytes)
    final iRobot = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // programState (float64, 8 bytes)
    final programState = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // safetyOIn (uint16, 2 bytes)
    final safetyOIn = byteData.getUint16(offset, Endian.little);
    offset += 2;

    // safetyOOut (uint16, 2 bytes)
    final safetyOOut = byteData.getUint16(offset, Endian.little);
    offset += 2;

    // reserve4 (byte[76], 76 bytes)
    final reserve4 = List<int>.generate(76, (i) => byteData.getUint8(offset + i));
    offset += 76;

    // Helper function to read float64 array
    List<double> readFloat64Array(int count) {
      final list = <double>[];
      for (int i = 0; i < count; i++) {
        list.add(byteData.getFloat64(offset, Endian.little));
        offset += 8;
      }
      return list;
    }

    // Helper function to read byte array
    List<int> readByteArray(int count) {
      final list = List<int>.generate(count, (i) => byteData.getUint8(offset + i));
      offset += count;
      return list;
    }

    // qTarget (float64[6], 48 bytes)
    final qTarget = readFloat64Array(6);

    // qDTarget (float64[6], 48 bytes)
    final qDTarget = readFloat64Array(6);

    // qDDTarget (float64[6], 48 bytes)
    final qDDTarget = readFloat64Array(6);

    // iTarget (float64[6], 48 bytes)
    final iTarget = readFloat64Array(6);

    // mTarget (float64[6], 48 bytes)
    final mTarget = readFloat64Array(6);

    // qActual (float64[6], 48 bytes)
    final qActual = readFloat64Array(6);

    // qDActual (float64[6], 48 bytes)
    final qDActual = readFloat64Array(6);

    // iActual (float64[6], 48 bytes)
    final iActual = readFloat64Array(6);

    // actualTCPForce (float64[6], 48 bytes)
    final actualTCPForce = readFloat64Array(6);

    // toolVectorActual (float64[6], 48 bytes)
    final toolVectorActual = readFloat64Array(6);

    // tcpSpeedActual (float64[6], 48 bytes)
    final tcpSpeedActual = readFloat64Array(6);

    // tcpForce (float64[6], 48 bytes)
    final tcpForce = readFloat64Array(6);

    // toolVectorTarget (float64[6], 48 bytes)
    final toolVectorTarget = readFloat64Array(6);

    // tcpSpeedTarget (float64[6], 48 bytes)
    final tcpSpeedTarget = readFloat64Array(6);

    // motorTemperatures (float64[6], 48 bytes)
    final motorTemperatures = readFloat64Array(6);

    // jointModes (float64[6], 48 bytes)
    final jointModes = readFloat64Array(6);

    // vActual (float64[6], 48 bytes)
    final vActual = readFloat64Array(6);

    // handType (byte[4], 4 bytes)
    final handType = readByteArray(4);

    // user (byte, 1 byte)
    final user = byteData.getUint8(offset);
    offset += 1;

    // tool (byte, 1 byte)
    final tool = byteData.getUint8(offset);
    offset += 1;

    // runQueuedCmd (byte, 1 byte)
    final runQueuedCmd = byteData.getUint8(offset);
    offset += 1;

    // pauseCmdFlag (byte, 1 byte)
    final pauseCmdFlag = byteData.getUint8(offset);
    offset += 1;

    // velocityRatio (byte, 1 byte)
    final velocityRatio = byteData.getUint8(offset);
    offset += 1;

    // accelerationRatio (byte, 1 byte)
    final accelerationRatio = byteData.getUint8(offset);
    offset += 1;

    // reserve5 (byte, 1 byte)
    final reserve5 = byteData.getUint8(offset);
    offset += 1;

    // xyzVelocityRatio (byte, 1 byte)
    final xyzVelocityRatio = byteData.getUint8(offset);
    offset += 1;

    // rVelocityRatio (byte, 1 byte)
    final rVelocityRatio = byteData.getUint8(offset);
    offset += 1;

    // xyzAccelerationRatio (byte, 1 byte)
    final xyzAccelerationRatio = byteData.getUint8(offset);
    offset += 1;

    // rAccelerationRatio (byte, 1 byte)
    final rAccelerationRatio = byteData.getUint8(offset);
    offset += 1;

    // reserve6 (byte[2], 2 bytes)
    final reserve6 = readByteArray(2);

    // brakeStatus (byte, 1 byte)
    final brakeStatus = byteData.getUint8(offset);
    offset += 1;

    // enableStatus (byte, 1 byte)
    final enableStatus = byteData.getUint8(offset);
    offset += 1;

    // dragStatus (byte, 1 byte)
    final dragStatus = byteData.getUint8(offset);
    offset += 1;

    // runningStatus (byte, 1 byte)
    final runningStatus = byteData.getUint8(offset);
    offset += 1;

    // errorStatus (byte, 1 byte)
    final errorStatus = byteData.getUint8(offset);
    offset += 1;

    // jogStatusCR (byte, 1 byte)
    final jogStatusCR = byteData.getUint8(offset);
    offset += 1;

    // crRobotType (byte, 1 byte)
    final crRobotType = byteData.getUint8(offset);
    offset += 1;

    // dragButtonSignal (byte, 1 byte)
    final dragButtonSignal = byteData.getUint8(offset);
    offset += 1;

    // enableButtonSignal (byte, 1 byte)
    final enableButtonSignal = byteData.getUint8(offset);
    offset += 1;

    // recordButtonSignal (byte, 1 byte)
    final recordButtonSignal = byteData.getUint8(offset);
    offset += 1;

    // reappearButtonSignal (byte, 1 byte)
    final reappearButtonSignal = byteData.getUint8(offset);
    offset += 1;

    // jawButtonSignal (byte, 1 byte)
    final jawButtonSignal = byteData.getUint8(offset);
    offset += 1;

    // sixForceOnline (byte, 1 byte)
    final sixForceOnline = byteData.getUint8(offset);
    offset += 1;

    // collisionState (byte, 1 byte)
    final collisionState = byteData.getUint8(offset);
    offset += 1;

    // armApproachState (byte, 1 byte)
    final armApproachState = byteData.getUint8(offset);
    offset += 1;

    // j4ApproachState (byte, 1 byte)
    final j4ApproachState = byteData.getUint8(offset);
    offset += 1;

    // j5ApproachState (byte, 1 byte)
    final j5ApproachState = byteData.getUint8(offset);
    offset += 1;

    // j6ApproachState (byte, 1 byte)
    final j6ApproachState = byteData.getUint8(offset);
    offset += 1;

    // reserve7 (byte[61], 61 bytes)
    final reserve7 = readByteArray(61);

    // vibrationDisZ (float64, 8 bytes)
    final vibrationDisZ = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // currentCommandId (uint64, 8 bytes)
    final currentCommandId = byteData.getUint64(offset, Endian.little);
    offset += 8;

    // mActual (float64[6], 48 bytes)
    final mActual = readFloat64Array(6);

    // load (float64, 8 bytes)
    final load = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // centerX (float64, 8 bytes)
    final centerX = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // centerY (float64, 8 bytes)
    final centerY = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // centerZ (float64, 8 bytes)
    final centerZ = byteData.getFloat64(offset, Endian.little);
    offset += 8;

    // userValue (float64[6], 48 bytes)
    final userValue = readFloat64Array(6);

    // toolValue (float64[6], 48 bytes)
    final toolValue = readFloat64Array(6);

    // reserve8 (byte[8], 8 bytes)
    final reserve8 = readByteArray(8);

    // sixForceValue (float64[6], 48 bytes)
    final sixForceValue = readFloat64Array(6);

    // targetQuaternion (float64[4], 32 bytes)
    final targetQuaternion = readFloat64Array(4);

    // actualQuaternion (float64[4], 32 bytes)
    final actualQuaternion = readFloat64Array(4);

    // autoManualMode (uint16, 2 bytes)
    final autoManualMode = byteData.getUint16(offset, Endian.little);
    offset += 2;

    // exportStatus (uint16, 2 bytes)
    final exportStatus = byteData.getUint16(offset, Endian.little);
    offset += 2;

    // safetyState (byte, 1 byte)
    final safetyState = byteData.getUint8(offset);
    offset += 1;

    // reserve9 (byte[19], 19 bytes)
    final reserve9 = readByteArray(19);

    return RobotFeedbackData(
      len: len,
      reserve: reserve,
      digitalInputs: digitalInputs,
      digitalOutputs: digitalOutputs,
      robotMode: robotMode,
      timeStamp: timeStamp,
      runTime: runTime,
      testValue: testValue,
      reserve2: reserve2,
      speedScaling: speedScaling,
      reserve3: reserve3,
      vRobot: vRobot,
      iRobot: iRobot,
      programState: programState,
      safetyOIn: safetyOIn,
      safetyOOut: safetyOOut,
      reserve4: reserve4,
      qTarget: qTarget,
      qDTarget: qDTarget,
      qDDTarget: qDDTarget,
      iTarget: iTarget,
      mTarget: mTarget,
      qActual: qActual,
      qDActual: qDActual,
      iActual: iActual,
      actualTCPForce: actualTCPForce,
      toolVectorActual: toolVectorActual,
      tcpSpeedActual: tcpSpeedActual,
      tcpForce: tcpForce,
      toolVectorTarget: toolVectorTarget,
      tcpSpeedTarget: tcpSpeedTarget,
      motorTemperatures: motorTemperatures,
      jointModes: jointModes,
      vActual: vActual,
      handType: handType,
      user: user,
      tool: tool,
      runQueuedCmd: runQueuedCmd,
      pauseCmdFlag: pauseCmdFlag,
      velocityRatio: velocityRatio,
      accelerationRatio: accelerationRatio,
      reserve5: reserve5,
      xyzVelocityRatio: xyzVelocityRatio,
      rVelocityRatio: rVelocityRatio,
      xyzAccelerationRatio: xyzAccelerationRatio,
      rAccelerationRatio: rAccelerationRatio,
      reserve6: reserve6,
      brakeStatus: brakeStatus,
      enableStatus: enableStatus,
      dragStatus: dragStatus,
      runningStatus: runningStatus,
      errorStatus: errorStatus,
      jogStatusCR: jogStatusCR,
      crRobotType: crRobotType,
      dragButtonSignal: dragButtonSignal,
      enableButtonSignal: enableButtonSignal,
      recordButtonSignal: recordButtonSignal,
      reappearButtonSignal: reappearButtonSignal,
      jawButtonSignal: jawButtonSignal,
      sixForceOnline: sixForceOnline,
      collisionState: collisionState,
      armApproachState: armApproachState,
      j4ApproachState: j4ApproachState,
      j5ApproachState: j5ApproachState,
      j6ApproachState: j6ApproachState,
      reserve7: reserve7,
      vibrationDisZ: vibrationDisZ,
      currentCommandId: currentCommandId,
      mActual: mActual,
      load: load,
      centerX: centerX,
      centerY: centerY,
      centerZ: centerZ,
      userValue: userValue,
      toolValue: toolValue,
      reserve8: reserve8,
      sixForceValue: sixForceValue,
      targetQuaternion: targetQuaternion,
      actualQuaternion: actualQuaternion,
      autoManualMode: autoManualMode,
      exportStatus: exportStatus,
      safetyState: safetyState,
      reserve9: reserve9,
    );
  }
}

