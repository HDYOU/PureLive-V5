import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:live_net/live_net.dart';
import 'package:live_proxy/live_proxy.dart';
import 'package:pure_live/platform/embedded_proxy_core.dart';

/// Owns the single process-wide concord core (`libpurelive_concord.so`) and its loopback listeners.
///
/// concord is driven over JSON-RPC 2.0 sessions instead of a start-with-config call:
/// `core.hello` → `core.init` → `config.apply` (a Clash profile written into the core's
/// home) → `engine.start`. The profile carries `external-controller` + `secret`, so once
/// the engine runs the app keeps using [ClashApiBridgeDriver] unchanged.
///
/// Session plumbing goes through purelive_concord's `pl_concord_*` ABI (a rename of concord's
/// `crates/ffi`: `pl_concord_start` builds the core once per process,
/// `pl_concord_init_dart_api` enables Dart-port delivery, `pl_concord_open` returns a session
/// whose frames arrive on a `ReceivePort` as `Uint8List`).
final class EmbeddedConcordController implements EmbeddedProxyCore {
  static final _Bindings? _native = _Bindings.load();
  static final ProxyCoreLifecycle _lifecycle = ProxyCoreLifecycle();
  static final Set<_CoreHandle> _handles = <_CoreHandle>{};

  /// Why [isSupported] is false: the path tried and the failure it produced, so the
  /// proxy page can say what to fix instead of only "内核没有启动".
  static String? _loadError;

  /// Lowest JSON-RPC protocol the host speaks; concord `schema/api.json` `version` is 1.
  static const int protocolMin = 1;

  /// Highest JSON-RPC protocol the host speaks.
  static const int protocolMax = 1;

  @override
  bool get isSupported => _native != null;

  @override
  String? get unsupportedReason => _native != null ? null : _loadError;

  @override
  Future<ClashApiBridgeDriver> start(
    List<ProxyNode> nodes, {
    Map<SiteRoutingBucket, String> initialSelections = const {},
  }) async {
    final native = _native;
    if (native == null) throw UnsupportedError('concord');
    return await _lifecycle.start((session) => _open(native, session, nodes, initialSelections), _stopAll);
  }

  @override
  Future<void> stop() => _lifecycle.stop();

  /// Tears down every live core: `engine.stop`, close the session, drop its home.
  static void _stopAll() {
    for (final handle in _handles.toList()) {
      unawaited(handle.shutdown());
    }
  }

  Future<ClashApiBridgeDriver> _open(
    _Bindings native,
    Object sessionKey,
    List<ProxyNode> nodes,
    Map<SiteRoutingBucket, String> initialSelections,
  ) async {
    final listeners = <ServerSocket>[];
    Future<int> reserve() async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      listeners.add(socket);
      return socket.port;
    }

    final ports = <SiteRoutingBucket, int>{};
    final int probePort;
    final int apiPort;
    try {
      for (final bucket in SiteRoutingBucket.values) {
        if (bucket != SiteRoutingBucket.domesticDirect) {
          ports[bucket] = await reserve();
        }
      }
      probePort = await reserve();
      apiPort = await reserve();
    } finally {
      await Future.wait(listeners.map((socket) => socket.close()));
    }

    final random = Random.secure();
    final secret = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    final profile = ConcordProfileBuilder.buildLoopbackProfile(
      nodes: nodes,
      bucketPorts: ports,
      controllerPort: apiPort,
      secret: secret,
      probePort: probePort,
      initialSelections: initialSelections,
    );

    final home = await Directory.systemTemp.createTemp('purelive_concord_');
    final profileFile = File('${home.path}${Platform.pathSeparator}profile.yaml');
    await profileFile.writeAsString(profile, flush: true);

    native.build();
    final handle = _CoreHandle(home);
    _handles.add(handle);
    try {
      final session = await _ConcordSession.open(native);
      handle.session = session;
      await session.call('core.hello', {
        'protocol': {'min': protocolMin, 'max': protocolMax},
        'client': {'name': 'PureLive', 'version': '6.1.4'},
        'capabilities': const <String>[],
      });
      await session.call('core.init', {'home': home.path, if (Platform.isAndroid) 'sdkInt': _androidSdkInt()});
      // A concord built for embedding runs with `ControlOptions.profile_controller = false`
      // (`crates/embed/src/lib.rs`), so the profile's own `external-controller`/`secret` are
      // ignored and nothing listens: for an embedded core the controller is a *host* setting.
      // `host` carries it into the same apply (`HostSettings.externalController` / `.secret`),
      // which is the only channel a host has. Without it the Clash REST API the driver runs on
      // never answers, and startup dies in the readiness poll with a bare time-out.
      await session.call('config.apply', {
        'source': {
          'whole': {
            'path': profileFile.path,
            'host': {
              'externalController': '127.0.0.1:$apiPort',
              'secret': secret,
            },
          },
        },
      });
      await session.call('engine.start', {'systemProxy': null});
      await _verifyListeners(ports, probePort);
    } on Object {
      await handle.shutdown();
      rethrow;
    }

    final routes = {for (final entry in ports.entries) entry.key: HttpProxyRoute('127.0.0.1', entry.value)};
    final apiBaseUrl = 'http://127.0.0.1:$apiPort';
    try {
      await _waitUntilReady(apiBaseUrl, secret);
    } on Object {
      await handle.shutdown();
      rethrow;
    }
    return _EmbeddedConcordDriver(
      sessionKey: sessionKey,
      handle: handle,
      apiBaseUrl: apiBaseUrl,
      secret: secret,
      proxyRoute: routes[SiteRoutingBucket.overseasGlobal]!,
      bucketRoutes: routes,
      bucketSelectors: {for (final bucket in ports.keys) bucket: 'sel-${bucket.name}'},
      probeRoute: HttpProxyRoute('127.0.0.1', probePort),
    );
  }

  /// A core that cannot bind one of the profile's listeners still reports a started engine: the
  /// port is simply absent from the listening set (`crates/inbound/src/listeners.rs`, "a port that
  /// fails to bind is omitted … and retried on the next reload"). The app then dials a closed
  /// loopback port and every proxied request ends in `Connection refused`, so the check that
  /// matters is a real TCP connect to each port the profile asked for.
  ///
  /// Concord's own view of this is `engine.state`, but that method is a *stream*: its answer is a
  /// snapshot event, and this session only reads unary replies (`_onMessage` drops anything without
  /// an `id`). Reading it would mean subscribing to the stream, so the ports themselves are the
  /// evidence reported here.
  static Future<void> _verifyListeners(
    Map<SiteRoutingBucket, int> ports,
    int probePort,
  ) async {
    final dead = <String>[];
    Future<void> probe(String label, int port) async {
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(seconds: 2),
        );
        socket.destroy();
      } on Object {
        dead.add('$label 127.0.0.1:$port');
      }
    }

    await Future.wait([
      for (final entry in ports.entries) probe('in-${entry.key.name}', entry.value),
      probe('in-probe', probePort),
    ]);
    if (dead.isNotEmpty) {
      throw StateError('concord listeners are not serving: ${dead.join('; ')}');
    }
  }

  static int _androidSdkInt() {
    try {
      final raw = Process.runSync('getprop', const ['ro.build.version.sdk']);
      return int.tryParse((raw.stdout as String).trim()) ?? 0;
    } on Object {
      return 0;
    }
  }

  Future<void> _waitUntilReady(String apiBaseUrl, String secret) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    var cancelled = false;
    Future<void> poll() async {
      while (!cancelled) {
        try {
          final req = await client.getUrl(Uri.parse('$apiBaseUrl/version'));
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
          final res = await req.close();
          await res.drain<void>();
          if (res.statusCode == HttpStatus.ok) return;
        } on SocketException {
          // The engine may still be binding its controller.
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      throw StateError('concord stopped during startup');
    }

    try {
      // The controller starts listening as the apply settles, so give it a little room.
      await poll().timeout(const Duration(seconds: 6));
    } finally {
      cancelled = true;
      client.close(force: true);
    }
  }
}

/// One started core: its session, its home directory, and how to end both.
final class _CoreHandle {
  new(this.home);

  final Directory home;
  _ConcordSession? session;
  bool _stopped = false;

  Future<void> shutdown() async {
    if (_stopped) return;
    _stopped = true;
    final live = session;
    if (live != null) {
      try {
        await live.call('engine.stop', null, const Duration(seconds: 2));
      } on Object {
        // A core that already stopped answers nothing; closing the session is enough.
      }
      live.close();
    }
    try {
      await home.delete(recursive: true);
    } on Object {
      // The core may still hold its home; the OS temp cleaner takes it later.
    }
    EmbeddedConcordController._handles.remove(this);
  }
}

final class _EmbeddedConcordDriver extends ClashApiBridgeDriver {
  new({
    required this.sessionKey,
    required this.handle,
    required super.apiBaseUrl,
    required super.secret,
    required super.proxyRoute,
    required super.bucketRoutes,
    required super.bucketSelectors,
    required super.probeRoute,
  }) : super(probeSelector: 'sel-probe', selectorGroup: 'sel-overseasGlobal');

  final Object sessionKey;
  final _CoreHandle handle;

  // The profile names every node by its stable id.
  @override
  String targetNameFor(ProxyNode node) => node.id;

  @override
  ProxyDriverKind get kind => ProxyDriverKind.concordLoopback;

  @override
  bool get isRunning => super.isRunning && EmbeddedConcordController._lifecycle.owns(sessionKey);

  @override
  Future<void> dispose() async {
    final stopping = EmbeddedConcordController._lifecycle.stop(sessionKey);
    await super.dispose();
    await stopping;
  }
}

/// One JSON-RPC 2.0 session with the core, framed one message per Dart-port delivery.
final class _ConcordSession {
  new(this._bindings, this._id, this._port);

  static Future<_ConcordSession> open(_Bindings bindings) async {
    final port = ReceivePort();
    final id = bindings.open(port.sendPort.nativePort);
    if (id == 0) {
      port.close();
      throw StateError('concord session unavailable');
    }
    final session = _ConcordSession(bindings, id, port);
    port.listen(session._onMessage, onError: (Object _) {}, cancelOnError: false);
    return session;
  }

  final _Bindings _bindings;
  final int _id;
  final ReceivePort _port;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  int _nextId = 0;
  bool _closed = false;

  void _onMessage(Object? message) {
    final Uint8List bytes;
    if (message is Uint8List) {
      bytes = message;
    } else if (message is List<int>) {
      bytes = Uint8List.fromList(message);
    } else {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on Object {
      return;
    }
    if (decoded is! Map<String, Object?>) return;
    final id = decoded['id'];
    if (id is! int) return; // notifications and stream events are unused here
    final completer = _pending.remove(id);
    if (completer == null) return;
    final error = decoded['error'];
    if (error != null) {
      // The core puts the reason in `message`; dropping it leaves callers with a bare code.
      final code = error is Map ? error['code'] : null;
      final reason = error is Map ? error['message'] : null;
      final data = error is Map ? error['data'] : null;
      completer.completeError(
        StateError('concord rpc $code: $reason${data == null ? '' : ' ($data)'}'),
      );
    } else {
      final result = decoded['result'];
      completer.complete(result is Map<String, Object?> ? result : const <String, Object?>{});
    }
  }

  /// Calls [method] and completes with its result object.
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 6),
  ]) async {
    if (_closed) throw StateError('concord session closed');
    final id = ++_nextId;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    final payload = utf8.encode(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': ?params}));
    try {
      using((arena) {
        final buffer = arena<Uint8>(payload.length);
        buffer.asTypedList(payload.length).setAll(0, payload);
        if (_bindings.send(_id, buffer, payload.length) == 0) {
          _pending.remove(id);
          throw StateError('concord session gone');
        }
      });
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      rethrow;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _bindings.close(_id);
    _port.close();
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('concord session closed'));
      }
    }
    _pending.clear();
  }
}

/// Checked ABI-v1 bindings for `libpurelive_concord.so` (native/purelive_concord, whose
/// `include/purelive_concord.h` is the contract these lookups must match).
final class _Bindings {
  new(DynamicLibrary lib)
    : _start = lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>), int Function(Pointer<Void>, Pointer<Void>)>(
        'pl_concord_start',
      ),
      _initDartApi = lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'pl_concord_init_dart_api',
      ),
      _open = lib.lookupFunction<Uint64 Function(Int64), int Function(int)>('pl_concord_open'),
      _send = lib
          .lookupFunction<Int32 Function(Uint64, Pointer<Uint8>, IntPtr), int Function(int, Pointer<Uint8>, int)>(
            'pl_concord_send',
          ),
      _close = lib.lookupFunction<Void Function(Uint64), void Function(int)>('pl_concord_close');

  static _Bindings? load() {
    if ((!Platform.isAndroid && !Platform.isLinux && !Platform.isWindows && !Platform.isMacOS) ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      EmbeddedConcordController._loadError = '当前平台不支持内置 concord 内核';
      return null;
    }
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final sep = Platform.pathSeparator;
    final candidates = Platform.isWindows
        ? <String>['$exeDir${sep}purelive_concord.dll']
        : Platform.isLinux
        ? <String>['$exeDir${sep}lib${sep}libpurelive_concord.so', '$exeDir${sep}libpurelive_concord.so']
        : Platform.isMacOS
        ? <String>[
            '$exeDir$sep..${sep}Frameworks${sep}libpurelive_concord.dylib',
            '$exeDir${sep}libpurelive_concord.dylib',
          ]
        : const <String>['libpurelive_concord.so'];
    for (final path in candidates) {
      try {
        final bindings = _Bindings(DynamicLibrary.open(path));
        // A host that cannot reach Dart's native API cannot open sessions.
        final code = bindings._initDartApi(NativeApi.initializeApiDLData);
        if (code != 0) {
          EmbeddedConcordController._loadError = '$path: pl_concord_init_dart_api 返回 $code';
          continue;
        }
        EmbeddedConcordController._loadError = null;
        return bindings;
      } on Object catch (error) {
        EmbeddedConcordController._loadError = '$path: $error';
      }
    }
    return null;
  }

  final int Function(Pointer<Void>, Pointer<Void>) _start;
  final int Function(Pointer<Void>) _initDartApi;
  final int Function(int) _open;
  final int Function(int, Pointer<Uint8>, int) _send;
  final void Function(int) _close;

  bool _built = false;

  /// `pl_concord_start` builds the core once per process and answers 0 once it runs;
  /// the thread hook stays null because no JVM thread needs attaching on the Dart path.
  void build() {
    if (_built) return;
    if (_start(nullptr, nullptr) != 0) throw StateError('concord core did not start');
    _built = true;
  }

  int open(int port) => _open(port);
  int send(int session, Pointer<Uint8> data, int length) => _send(session, data, length);
  void close(int session) => _close(session);
}
