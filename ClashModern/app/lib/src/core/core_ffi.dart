import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'core_client.dart';
import 'models.dart';

const int _expectedAbiVersion = 1;

typedef _CmAbiVersionNative = Uint32 Function();
typedef _CmAbiVersionDart = int Function();

typedef _CmEngineOpenNative = Pointer<Void> Function(
  Pointer<Utf8> homeDir,
  Pointer<Utf8> legacyDir,
  Pointer<Utf8> coreBin,
  Pointer<Utf8> platformMode,
  Pointer<Pointer<Utf8>> errOut,
);
typedef _CmEngineOpenDart = Pointer<Void> Function(
  Pointer<Utf8> homeDir,
  Pointer<Utf8> legacyDir,
  Pointer<Utf8> coreBin,
  Pointer<Utf8> platformMode,
  Pointer<Pointer<Utf8>> errOut,
);

typedef _CmEngineCloseNative = Void Function(Pointer<Void> engine);
typedef _CmEngineCloseDart = void Function(Pointer<Void> engine);

typedef _CmEventCallbackNative = Void Function(
  Pointer<Utf8> eventJson,
  Pointer<Void> userData,
);

typedef _CmEngineSetEventCbNative = Void Function(
  Pointer<Void> engine,
  Pointer<NativeFunction<_CmEventCallbackNative>> cb,
  Pointer<Void> userData,
);
typedef _CmEngineSetEventCbDart = void Function(
  Pointer<Void> engine,
  Pointer<NativeFunction<_CmEventCallbackNative>> cb,
  Pointer<Void> userData,
);

typedef _CmEngineCallNative = Pointer<Utf8> Function(
  Pointer<Void> engine,
  Pointer<Utf8> method,
  Pointer<Utf8> argsJson,
);
typedef _CmEngineCallDart = Pointer<Utf8> Function(
  Pointer<Void> engine,
  Pointer<Utf8> method,
  Pointer<Utf8> argsJson,
);

typedef _CmStringFreeNative = Void Function(Pointer<Utf8> ptr);
typedef _CmStringFreeDart = void Function(Pointer<Utf8> ptr);

typedef _CmTrimMemoryNative = Void Function(Pointer<Void> engine);
typedef _CmTrimMemoryDart = void Function(Pointer<Void> engine);

class FfiCoreClient implements CoreClient {
  FfiCoreClient({this.libraryPathOverride});

  final String? libraryPathOverride;

  final StreamController<Json> _eventsController =
      StreamController<Json>.broadcast();
  final Map<int, Completer<dynamic>> _pending = {};

  Isolate? _worker;
  SendPort? _workerPort;
  ReceivePort? _hostPort;
  StreamSubscription<dynamic>? _hostSub;
  Completer<void>? _opening;
  bool _open = false;
  bool _closed = false;
  int _nextId = 1;

  static const _slowMethods = {'update-core', 'update-mmdb', 'update-geo'};

  @override
  Stream<Json> get events => _eventsController.stream;

  @override
  bool get isOpen => _open && !_closed;

  static String resolveLibraryPath([String? override]) {
    final candidates = <String>[
      if (override != null && override.trim().isNotEmpty) override.trim(),
      if ((Platform.environment['CFW_MODERN_CORE_LIB'] ?? '').trim().isNotEmpty)
        Platform.environment['CFW_MODERN_CORE_LIB']!.trim(),
    ];

    final libName = Platform.isWindows
        ? 'clashmodern_core.dll'
        : Platform.isMacOS
        ? 'libclashmodern_core.dylib'
        : 'libclashmodern_core.so';

    if (!Platform.isAndroid) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      candidates.addAll([
        '$exeDir${Platform.pathSeparator}$libName',
        '$exeDir${Platform.pathSeparator}lib${Platform.pathSeparator}$libName',
        '$exeDir${Platform.pathSeparator}native${Platform.pathSeparator}$libName',
        '${Directory.current.path}${Platform.pathSeparator}$libName',
        '${Directory.current.path}${Platform.pathSeparator}target${Platform.pathSeparator}release${Platform.pathSeparator}$libName',
        '${Directory.current.path}${Platform.pathSeparator}target${Platform.pathSeparator}debug${Platform.pathSeparator}$libName',
      ]);
    } else {
      candidates.add(libName);
    }

    for (final path in candidates) {
      if (path == libName) return path;
      if (File(path).existsSync()) return path;
    }
    return libName;
  }

  @override
  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  }) {
    if (_open) return Future.value();
    if (_opening != null) return _opening!.future;

    final c = Completer<void>();
    _opening = c;
    _closed = false;

    () async {
      try {
        final libPath = resolveLibraryPath(libraryPathOverride);
        final hostPort = ReceivePort();
        _hostPort = hostPort;
        final readyCompleter = Completer<SendPort>();

        _hostSub = hostPort.listen((dynamic message) {
          if (message is SendPort && !readyCompleter.isCompleted) {
            readyCompleter.complete(message);
            return;
          }
          if (message is Map) {
            final kind = message['kind'];
            if (kind == 'event') {
              final raw = message['data'];
              if (raw is Map) {
                _eventsController.add(Map<String, dynamic>.from(raw));
              }
              return;
            }
            if (kind == 'response') {
              final id = message['id'] as int;
              final waiter = _pending.remove(id);
              if (waiter == null || waiter.isCompleted) return;
              final err = message['error'] as String?;
              if (err != null) {
                waiter.completeError(
                  CoreRpcException(err, message['method'] as String?),
                );
              } else {
                waiter.complete(message['result']);
              }
            }
          }
        });

        _worker = await Isolate.spawn(
          _workerEntry,
          hostPort.sendPort,
          debugName: 'ClashModernCoreWorker',
        );
        final workerPort = await readyCompleter.future;
        _workerPort = workerPort;

        await _sendWorkerRequest('__open__', {
          'libPath': libPath,
          'homeDir': homeDir,
          'legacyDir': legacyDir,
          'coreBin': coreBin,
          'platformMode': platformMode,
        });
        _open = true;
        c.complete();
      } catch (e, st) {
        _opening = null;
        if (!c.isCompleted) c.completeError(e, st);
        await close();
      }
    }();

    return c.future;
  }

  Future<dynamic> _sendWorkerRequest(String method, Json args) {
    final port = _workerPort;
    if (port == null || _closed) {
      return Future.error(CoreRpcException('Core engine is not open', method));
    }
    final id = _nextId++;
    final completer = Completer<dynamic>();
    _pending[id] = completer;
    port.send({'id': id, 'method': method, 'args': jsonEncode(args)});
    final timeout = _slowMethods.contains(method)
        ? const Duration(minutes: 10)
        : const Duration(seconds: 90);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('ui-rpc timeout: $method', timeout);
      },
    );
  }

  @override
  Future<dynamic> call(String method, [Json args = const {}]) {
    if (!isOpen) {
      return Future.error(CoreRpcException('Core engine is not open', method));
    }
    return _sendWorkerRequest(method, args);
  }

  @override
  Future<void> trimMemory() async {
    if (!isOpen) return;
    await _sendWorkerRequest('__trim__', const {});
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    if (_open && _workerPort != null) {
      try {
        await _sendWorkerRequest(
          'quit',
          const {},
        ).timeout(const Duration(seconds: 5));
      } catch (_) {}
      try {
        await _sendWorkerRequest(
          '__close__',
          const {},
        ).timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    _closed = true;
    _open = false;
    _opening = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(CoreRpcException('Core engine closed'));
      }
    }
    _pending.clear();
    await _hostSub?.cancel();
    _hostSub = null;
    _hostPort?.close();
    _hostPort = null;
    _worker?.kill(priority: Isolate.immediate);
    _worker = null;
    _workerPort = null;
  }

  static void _workerEntry(SendPort hostPort) {
    final inbox = ReceivePort();
    hostPort.send(inbox.sendPort);

    DynamicLibrary? lib;
    Pointer<Void> engine = nullptr;
    NativeCallable<_CmEventCallbackNative>? eventCallback;

    _CmEngineOpenDart? fnOpen;
    _CmEngineCloseDart? fnClose;
    _CmEngineSetEventCbDart? fnSetEventCb;
    _CmEngineCallDart? fnCall;
    _CmStringFreeDart? fnStringFree;
    _CmTrimMemoryDart? fnTrimMemory;

    String consumeCString(Pointer<Utf8> ptr) {
      if (ptr == nullptr) return '';
      try {
        return ptr.toDartString();
      } finally {
        fnStringFree?.call(ptr);
      }
    }

    inbox.listen((dynamic msg) {
      if (msg is! Map) return;
      final id = msg['id'] as int;
      final method = msg['method'] as String;
      final argsJson = msg['args'] as String? ?? '{}';

      void replyOk(dynamic result) {
        hostPort.send({
          'kind': 'response',
          'id': id,
          'method': method,
          'result': result,
        });
      }

      void replyErr(Object error) {
        hostPort.send({
          'kind': 'response',
          'id': id,
          'method': method,
          'error': error.toString(),
        });
      }

      try {
        if (method == '__open__') {
          final args = jsonDecode(argsJson) as Map<String, dynamic>;
          final libPath = args['libPath'] as String;
          lib = DynamicLibrary.open(libPath);
          if (lib!.providesSymbol('cm_engine_abi_version')) {
            final fnAbiVersion = lib!
                .lookupFunction<_CmAbiVersionNative, _CmAbiVersionDart>(
                  'cm_engine_abi_version',
                );
            final abiVersion = fnAbiVersion();
            if (abiVersion != _expectedAbiVersion) {
              throw StateError(
                'Core ABI version mismatch: expected $_expectedAbiVersion, got $abiVersion',
              );
            }
          }
          fnOpen = lib!.lookupFunction<_CmEngineOpenNative, _CmEngineOpenDart>(
            'cm_engine_open',
          );
          fnClose = lib!
              .lookupFunction<_CmEngineCloseNative, _CmEngineCloseDart>(
                'cm_engine_close',
              );
          fnSetEventCb = lib!
              .lookupFunction<
                _CmEngineSetEventCbNative,
                _CmEngineSetEventCbDart
              >('cm_engine_set_event_callback');
          fnCall = lib!.lookupFunction<_CmEngineCallNative, _CmEngineCallDart>(
            'cm_engine_call',
          );
          fnStringFree = lib!
              .lookupFunction<_CmStringFreeNative, _CmStringFreeDart>(
                'cm_string_free',
              );
          fnTrimMemory = lib!
              .lookupFunction<_CmTrimMemoryNative, _CmTrimMemoryDart>(
                'cm_engine_trim_memory',
              );

          final homePtr = (args['homeDir'] as String).toNativeUtf8();
          final legacyPtr = (args['legacyDir'] as String).toNativeUtf8();
          final corePtr = (args['coreBin'] as String).toNativeUtf8();
          final modePtr = (args['platformMode'] as String).toNativeUtf8();
          final errOutPtr = calloc<Pointer<Utf8>>();
          errOutPtr.value = nullptr;

          try {
            engine = fnOpen!(homePtr, legacyPtr, corePtr, modePtr, errOutPtr);
            final errText = consumeCString(errOutPtr.value);
            if (engine == nullptr) {
              throw StateError(
                errText.isEmpty ? 'cm_engine_open returned null' : errText,
              );
            }
          } finally {
            calloc.free(homePtr);
            calloc.free(legacyPtr);
            calloc.free(corePtr);
            calloc.free(modePtr);
            calloc.free(errOutPtr);
          }

          // Rust borrows the string for this call. Copy it synchronously on
          // the worker isolate before posting the decoded event to the UI.
          eventCallback = NativeCallable<_CmEventCallbackNative>.isolateLocal((
            Pointer<Utf8> rawJsonPtr,
            Pointer<Void> _,
          ) {
            if (rawJsonPtr == nullptr) return;
            try {
              final txt = rawJsonPtr.toDartString();
              final decoded = jsonDecode(txt);
              if (decoded is Map) {
                hostPort.send({
                  'kind': 'event',
                  'data': Map<String, dynamic>.from(decoded),
                });
              }
            } catch (_) {}
          });
          fnSetEventCb!(engine, eventCallback!.nativeFunction, nullptr);
          replyOk(true);
          return;
        }

        if (method == '__trim__') {
          if (engine != nullptr) {
            fnTrimMemory?.call(engine);
          }
          replyOk(true);
          return;
        }

        if (method == '__close__') {
          if (engine != nullptr) {
            fnClose?.call(engine);
            engine = nullptr;
          }
          eventCallback?.close();
          eventCallback = null;
          replyOk(true);
          inbox.close();
          return;
        }

        if (engine == nullptr || fnCall == null) {
          throw StateError('Core engine not initialized');
        }

        final mPtr = method.toNativeUtf8();
        final aPtr = argsJson.toNativeUtf8();
        try {
          final resPtr = fnCall!(engine, mPtr, aPtr);
          final raw = consumeCString(resPtr);
          if (raw.isEmpty) {
            throw StateError('cm_engine_call($method) returned empty response');
          }
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            if (decoded['error'] != null) {
              throw StateError(decoded['error'].toString());
            }
            if (decoded.containsKey('ok') && decoded['ok'] == false) {
              throw StateError((decoded['message'] ?? decoded).toString());
            }
            if (decoded.containsKey('result')) {
              replyOk(decoded['result']);
              return;
            }
          }
          replyOk(decoded);
        } finally {
          calloc.free(mPtr);
          calloc.free(aPtr);
        }
      } catch (e) {
        replyErr(e);
      }
    });
  }
}
