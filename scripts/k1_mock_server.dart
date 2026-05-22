import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const host = '127.0.0.1';
const commandPort = 29999;
const feedbackPort = 30004;
const scriptPort = 6601;

final _openServers = <ServerSocket>[];
Timer? _keepAliveTimer;

void logLine(String message) {
  final now = DateTime.now();
  final stamp =
      '${now.hour.toString().padLeft(2, '0')}:'
      '${now.minute.toString().padLeft(2, '0')}:'
      '${now.second.toString().padLeft(2, '0')}';
  stdout.writeln('[$stamp] $message');
}

void sendText(Socket socket, String message) {
  socket.add(utf8.encode('$message\n'));
  logLine('TX ${socket.remoteAddress.address}:${socket.remotePort}: $message');
}

Future<void> startCommandServer() async {
  final server = await ServerSocket.bind(host, commandPort, shared: true);
  _openServers.add(server);
  logLine('command server listening on $host:$commandPort');

  server.listen((socket) {
    logLine(
      'command client connected: '
      '${socket.remoteAddress.address}:${socket.remotePort}',
    );
    sendText(socket, 'Connected');

    socket.listen(
      (data) {
        final message = utf8.decode(data, allowMalformed: true).trim();
        if (message.isEmpty) return;

        logLine('RX 29999: $message');
        final upper = message.toUpperCase();
        if (upper.contains('ROBOTMODE()')) {
          sendText(socket, 'RobotMode()=7');
        } else if (upper.contains('GETSCRNAME()')) {
          sendText(socket, 'blockly_dobot_0406');
        } else if (upper.contains('RUNSCRIPT')) {
          sendText(socket, 'RunScript OK');
        } else if (upper.contains('STOP()')) {
          sendText(socket, 'Stop OK');
        } else if (upper.contains('ENABLE')) {
          sendText(socket, 'EnableRobot OK');
        } else if (upper.contains('CLEARERROR')) {
          sendText(socket, 'ClearError OK');
        } else {
          sendText(socket, 'OK');
        }
      },
      onDone: () => logLine('command client disconnected'),
      onError: (Object error) => logLine('command client error: $error'),
    );
  });
}

Uint8List feedbackPacket({int robotMode = 7, double programState = 1.0}) {
  final packet = Uint8List(1440);
  final data = ByteData.view(packet.buffer);

  data.setUint16(0, 1440, Endian.little);
  data.setUint64(24, robotMode, Endian.little);
  data.setUint64(32, DateTime.now().millisecondsSinceEpoch, Endian.little);
  data.setUint64(40, DateTime.now().millisecondsSinceEpoch ~/ 1000, Endian.little);
  data.setFloat64(64, 1.0, Endian.little); // SpeedScaling
  data.setFloat64(88, 48.0, Endian.little); // VRobot
  data.setFloat64(96, 0.0, Endian.little); // IRobot
  data.setFloat64(104, programState, Endian.little);
  data.setUint8(1027, 1); // EnableStatus
  data.setUint8(1029, 1); // RunningStatus
  data.setUint8(1030, 0); // ErrorStatus

  return packet;
}

Future<void> startFeedbackServer() async {
  final server = await ServerSocket.bind(host, feedbackPort, shared: true);
  _openServers.add(server);
  logLine('feedback server listening on $host:$feedbackPort');

  server.listen((socket) {
    logLine(
      'feedback client connected: '
      '${socket.remoteAddress.address}:${socket.remotePort}',
    );
    Timer? timer;
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      try {
        socket.add(feedbackPacket());
      } catch (_) {
        timer?.cancel();
      }
    });

    socket.listen(
      (_) {},
      onDone: () {
        timer?.cancel();
        logLine('feedback client disconnected');
      },
      onError: (Object error) {
        timer?.cancel();
        logLine('feedback client error: $error');
      },
    );
  });
}

Future<void> startScriptServer() async {
  final server = await ServerSocket.bind(host, scriptPort, shared: true);
  _openServers.add(server);
  logLine('script server listening on $host:$scriptPort');

  server.listen((socket) {
    logLine(
      'script client connected: '
      '${socket.remoteAddress.address}:${socket.remotePort}',
    );
    sendText(socket, 'Connect_Success');

    socket.listen(
      (data) {
        final raw = utf8.decode(data, allowMalformed: true);
        for (final command in splitCommands(raw)) {
          logLine('RX 6601: $command');
          unawaited(respondToScriptCommand(socket, command));
        }
      },
      onDone: () => logLine('script client disconnected'),
      onError: (Object error) => logLine('script client error: $error'),
    );
  });
}

List<String> splitCommands(String raw) {
  final parts = raw.split(RegExp(r'[\r\n]+'));
  return [
    for (final part in parts)
      if (part.trim().isNotEmpty) part.trim(),
  ];
}

Future<void> respondToScriptCommand(Socket socket, String command) async {
  final upper = command.toUpperCase();

  if (upper.startsWith('GET_SCRIPT_STATUS')) {
    sendText(socket, 'SCRIPT_ON');
    return;
  }

  if (upper.startsWith('STOP')) {
    sendText(socket, 'SCRIPT_STOPPED');
    return;
  }

  if (upper.startsWith('INIT_OUT_')) {
    sendText(socket, '${upper}_OKAY');
    return;
  }

  if (upper.startsWith('MANUAL_OUT_')) {
    sendText(socket, '${upper}_OKAY');
    return;
  }

  final work = parseWorkCommand(upper);
  if (work == null) {
    sendText(socket, 'OK');
    return;
  }

  final prefix = work.$1;
  final index = work.$2;
  sendText(socket, '${prefix}_START_$index');
  await Future<void>.delayed(const Duration(milliseconds: 800));

  if (prefix != 'INPUT' && prefix != 'CLEAN' && prefix != 'SHAKE') {
    sendText(socket, '${prefix}_MOTION_START_$index');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    sendText(socket, '${prefix}_MOTION_END_$index');
  }

  await Future<void>.delayed(const Duration(milliseconds: 800));
  sendText(socket, '${prefix}_END_$index');
}

(String, String)? parseWorkCommand(String command) {
  final patterns = <RegExp>[
    RegExp(r'^(E_SHAPING_OUTPUT)_(\d+)'),
    RegExp(r'^(SHAPING_OUTPUT)_(\d+)'),
    RegExp(r'^(E_OUTPUT)_(\d+)'),
    RegExp(r'^(OUTPUT)_(\d+)'),
    RegExp(r'^(SHAPING2)_(\d+)'),
    RegExp(r'^(SHAPING)_(\d+)'),
    RegExp(r'^(INPUT)_(\d+)'),
    RegExp(r'^(MOVE)_(\d+)'),
    RegExp(r'^(SHAKE)_(\d+)'),
    RegExp(r'^(CLEAN)_(\d+)'),
  ];

  for (final pattern in patterns) {
    final match = pattern.firstMatch(command);
    if (match != null) {
      return (match.group(1)!, match.group(2)!);
    }
  }

  return null;
}

void unawaited(Future<void> future) {}

Future<void> main() async {
  await Future.wait([
    startCommandServer(),
    startFeedbackServer(),
    startScriptServer(),
  ]);

  logLine('K1 mock server started');
  _keepAliveTimer = Timer.periodic(const Duration(minutes: 10), (_) {
    logLine('K1 mock server heartbeat');
  });
  await Completer<void>().future;
}
