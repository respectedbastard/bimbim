import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart';
import 'package:win32/win32.dart';

const _pipeName = r'\\.\pipe\vpnclient-vpnd';
const _serviceName = 'VpnClient';

/// HTTP/2 over the local byte-mode pipe opened by the Windows service.
class WindowsPipeConnector implements ClientTransportConnector {
  _PipeConnection? _pipe;

  @override
  String get authority => 'localhost';

  @override
  Future<void> get done => _pipe?.done ?? Future<void>.value();

  @override
  Future<ClientTransportConnection> connect() async {
    shutdown();
    final pipe = _PipeConnection(_openServicePipe());
    _pipe = pipe;
    return ClientTransportConnection.viaStreams(pipe.incoming, pipe.outgoing);
  }

  @override
  void shutdown() {
    _pipe?.close();
    _pipe = null;
  }
}

final _getPipeServerPid = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Int32 Function(Pointer, Pointer<Uint32>),
      int Function(Pointer, Pointer<Uint32>)
    >('GetNamedPipeServerProcessId');

HANDLE _openServicePipe() => using((arena) {
  final result = CreateFile(
    PCWSTR(_pipeName.toNativeUtf16(allocator: arena)),
    0x12018b, // Read, write data and attributes. No right to create instances.
    FILE_SHARE_NONE,
    null,
    OPEN_EXISTING,
    SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,
    null,
  );
  final pipe = result.value;
  if (!pipe.isValid) throw _pipeError('Open VPN service pipe', result.error);

  try {
    final serverPid = arena<Uint32>();
    if (_getPipeServerPid(pipe, serverPid) == 0 ||
        serverPid.value == 0 ||
        serverPid.value != _runningServicePid(arena)) {
      throw const SocketException(
        'The pipe does not belong to the VPN Client service',
      );
    }
    final mode = arena<Uint32>()..value = PIPE_NOWAIT;
    final modeResult = SetNamedPipeHandleState(pipe, mode, null, null);
    if (!modeResult.value) {
      throw _pipeError('Set nonblocking pipe mode', modeResult.error);
    }
    return pipe;
  } catch (_) {
    pipe.close();
    rethrow;
  }
});

int _runningServicePid(Arena arena) {
  final manager = OpenSCManager(null, null, SC_MANAGER_CONNECT);
  if (!manager.value.isValid) {
    throw _pipeError('Open Service Control Manager', manager.error);
  }
  try {
    final service = OpenService(
      manager.value,
      PCWSTR(_serviceName.toNativeUtf16(allocator: arena)),
      SERVICE_QUERY_STATUS,
    );
    if (!service.value.isValid) {
      throw _pipeError('Open VPN Client service', service.error);
    }
    try {
      final status = arena<SERVICE_STATUS_PROCESS>();
      final result = QueryServiceStatusEx(
        service.value,
        SC_STATUS_PROCESS_INFO,
        status.cast(),
        sizeOf<SERVICE_STATUS_PROCESS>(),
        arena<Uint32>(),
      );
      if (!result.value) {
        throw _pipeError('Query VPN Client service', result.error);
      }
      return status.ref.dwCurrentState == SERVICE_RUNNING
          ? status.ref.dwProcessId
          : 0;
    } finally {
      service.value.close();
    }
  } finally {
    manager.value.close();
  }
}

SocketException _pipeError(String operation, WIN32_ERROR code) =>
    SocketException(operation, osError: OSError('Windows error', code));

class _PipeConnection {
  _PipeConnection(this._handle) {
    _input = StreamController<List<int>>(
      onListen: () => _poll = Timer.periodic(_interval, (_) => _read()),
      onCancel: close,
    );
    _output.stream
        .asyncMap(_write)
        .listen(
          (_) {},
          onDone: close,
          onError: (Object error, StackTrace stack) => close(),
        );
  }

  static const _interval = Duration(milliseconds: 25);
  static const _bufferSize = 16384;
  final HANDLE _handle;
  final _buffer = calloc<Uint8>(_bufferSize);
  final _count = calloc<Uint32>();
  final _done = Completer<void>();
  late final StreamController<List<int>> _input;
  final _output = StreamController<List<int>>();
  Timer? _poll;
  bool _closed = false;

  Stream<List<int>> get incoming => _input.stream;
  StreamSink<List<int>> get outgoing => _output.sink;
  Future<void> get done => _done.future;

  void _read() {
    if (_closed || _input.isPaused) return;
    final result = ReadFile(_handle, _buffer, _bufferSize, _count, null);
    if (!result.value) {
      // A pipe with no bytes pending reports ERROR_NO_DATA in PIPE_NOWAIT mode.
      if (result.error != ERROR_NO_DATA) close();
      return;
    }
    if (_count.value > 0) {
      _input.add(Uint8List.fromList(_buffer.asTypedList(_count.value)));
    }
  }

  Future<void> _write(List<int> data) async {
    var position = 0;
    final stalled = Stopwatch()..start();
    while (!_closed && position < data.length) {
      final length = min(data.length - position, _bufferSize);
      _buffer.asTypedList(length).setRange(0, length, data, position);
      final result = WriteFile(_handle, _buffer, length, _count, null);
      if (!result.value) {
        throw _pipeError('Write to VPN service pipe', result.error);
      }
      if (_count.value > 0) {
        position += _count.value;
        stalled.reset();
      } else {
        if (stalled.elapsed >= const Duration(seconds: 3)) {
          throw const SocketException(
            'VPN Client service pipe write timed out',
          );
        }
        await Future<void>.delayed(_interval);
      }
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _poll?.cancel();
    _handle.close();
    calloc.free(_count);
    calloc.free(_buffer);
    if (!_input.isClosed) unawaited(_input.close());
    if (!_output.isClosed) unawaited(_output.close());
    _done.complete();
  }
}
