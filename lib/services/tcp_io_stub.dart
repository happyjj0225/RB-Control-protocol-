import 'dart:async';
import 'dart:typed_data';

Never _unsupported() {
  throw UnsupportedError('TCP sockets are not supported on web builds.');
}

class Directory {
  Directory(this.path);

  final String path;

  static Directory get current => Directory('');
}

class InternetAddress {
  const InternetAddress._();

  static const InternetAddress anyIPv4 = InternetAddress._();
}

class Process {
  Future<int> get exitCode => _unsupported();

  bool kill([dynamic signal]) => _unsupported();

  static Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    dynamic mode,
  }) => _unsupported();
}

class ServerSocket {
  Future<void> close() => _unsupported();

  StreamSubscription<Socket> listen(
    void Function(Socket socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _unsupported();

  static Future<ServerSocket> bind(
    dynamic address,
    int port, {
    int backlog = 0,
    bool v6Only = false,
    bool shared = false,
  }) => _unsupported();
}

class Socket {
  dynamic get remoteAddress => _unsupported();

  int get remotePort => _unsupported();

  void add(List<int> data) => _unsupported();

  Future<void> flush() => _unsupported();

  Future<void> close() => _unsupported();

  void destroy() => _unsupported();

  StreamSubscription<Uint8List> listen(
    void Function(Uint8List data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _unsupported();

  static Future<Socket> connect(
    dynamic host,
    int port, {
    dynamic sourceAddress,
    int sourcePort = 0,
    Duration? timeout,
  }) => _unsupported();
}
