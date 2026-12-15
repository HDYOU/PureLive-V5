import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:live_image_codec/src/decoder.dart';

/// Runs [RustImageDecoder] off the isolate that calls it.
///
/// The native decoder is synchronous: `pli_decode_into` returns only when the
/// whole picture is in the buffer, and a 3000×2000 JPEG holds the calling
/// isolate for ~18 ms. On the UI isolate that is a dropped frame, so the async
/// API ([RustImageDecoder.decodeRgbaAsync], [RustImageDecoder.decodeAsync])
/// hands the decode to a background isolate and comes back only for the upload.
///
/// The pixels travel back as [TransferableTypedData], i.e. the buffer is
/// *moved* into the UI isolate instead of being allocated and filled there —
/// on the 2-core test box a 512×512 copy costs 1.4 ms by itself.
///
/// Each worker loads the library itself and keeps its own buffers, so a worker
/// reused for a hundred covers allocates once. Rust's rayon pool is per worker
/// and sized by [RustImageDecoder.configure].
abstract final class DecodeWorkers {
  /// One worker by default: a single decode already uses every core through
  /// rayon, so a second worker mostly competes for the same cores. Raise it
  /// for many small pictures (avatars, emoji), where per-image parallelism is
  /// too coarse to fill the machine.
  ///
  /// None under `flutter test`: the widget tester runs on a fake clock, and a
  /// spawned isolate's messages are only delivered on the real event loop, so
  /// a worker started there never answers. Tests decode inline unless they ask
  /// for a worker with [workers].
  static int _desired = Platform.environment['FLUTTER_TEST'] == 'true' ? 0 : 1;

  static int _threads = 0;
  static final List<_Slot> _slots = <_Slot>[];
  static final Map<int, Completer<RgbaImage>> _pending =
      <int, Completer<RgbaImage>>{};
  static int _nextId = 1;
  static Future<void>? _growing;

  /// How many background isolates are alive right now.
  static int get workerCount => _slots.length;

  /// How many background isolates decode. `0` decodes inline, on the caller.
  static int get workers => _desired;

  static set workers(int value) {
    _desired = value < 0 ? 0 : value;
    while (_slots.length > _desired) {
      _slots.removeLast().close();
    }
  }

  /// Decodes [bytes] on a worker; falls back to the calling isolate when no
  /// worker can be started or [workers] is `0`.
  static Future<RgbaImage> decode(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) async {
    final slot = await _pick();
    if (slot == null) {
      return RustImageDecoder.decodeRgba(
        bytes,
        maxDimension: maxDimension,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    }
    final id = _nextId++;
    final completer = Completer<RgbaImage>();
    _pending[id] = completer;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      TransferableTypedData.fromList(<Uint8List>[bytes]),
      maxDimension,
      maxWidth,
      maxHeight,
      slot.replyPort,
    ]);
    try {
      return await completer.future;
    } finally {
      _pending.remove(id);
      slot.inFlight--;
    }
  }

  /// Applies a Rust thread count to the workers already running and to the
  /// ones started later.
  static void configure({int threads = 0}) {
    _threads = threads;
    for (final slot in _slots) {
      slot.port.send(<Object?>[-1, threads]);
    }
  }

  /// Kills every worker; decodes still queued fail with a [StateError]. The
  /// next [decode] spawns fresh ones, so this is what a test tearDown wants
  /// (an idle worker would otherwise keep the test process alive).
  static void shutdown() {
    final slots = List<_Slot>.of(_slots);
    _slots.clear();
    _growing = null;
    for (final slot in slots) {
      slot.close();
    }
    final pending = List<Completer<RgbaImage>>.of(_pending.values);
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('decode workers were shut down'));
      }
    }
  }

  /// Spawns workers until the pool reaches [workers], then returns the least
  /// busy one (`null` when nothing could be started).
  static Future<_Slot?> _pick() async {
    if (_desired <= 0) return null;
    if (_slots.length < _desired) await _grow();
    final live = _slots.where((slot) => !slot.dead).toList();
    if (live.isEmpty) return null;
    live.sort((a, b) => a.inFlight.compareTo(b.inFlight));
    return live.first;
  }

  /// Serialised so that a burst of decodes on a cold pool spawns one worker,
  /// not one per caller.
  static Future<void> _grow() {
    final running = _growing;
    if (running != null) return running;
    final done = Completer<void>();
    _growing = done.future;
    _growNow().whenComplete(() {
      _growing = null;
      done.complete();
    });
    return done.future;
  }

  static Future<void> _growNow() async {
    while (_slots.length < _desired) {
      final slot = await _spawnOne();
      // A host that refuses isolates (`dart run` on some platforms, a
      // sandboxed test): stop trying and let the caller decode inline.
      if (slot == null) return;
      _slots.add(slot);
    }
  }

  static Future<_Slot?> _spawnOne() async {
    final ready = ReceivePort();
    try {
      final greeting = ready.first;
      final isolate = await Isolate.spawn(
        _workerMain,
        <Object?>[ready.sendPort, _threads],
        debugName: 'live_image_codec',
        errorsAreFatal: false,
      );
      final port = await greeting as SendPort;
      return _Slot(isolate, port);
    } on Object {
      return null;
    } finally {
      ready.close();
    }
  }

  /// Entry point of a worker: load the library once, then decode whatever
  /// arrives. A message with a negative id reconfigures instead of decoding.
  static void _workerMain(List<Object?> args) {
    final ready = args[0] as SendPort;
    final threads = args[1] as int;
    final port = ReceivePort();
    ready.send(port.sendPort);
    RustImageDecoder.load();
    if (threads > 0) RustImageDecoder.configure(threads: threads);
    port.listen((Object? message) {
      final job = message as List<Object?>;
      final id = job[0] as int;
      if (id < 0) {
        final count = job[1] as int;
        if (count > 0) RustImageDecoder.configure(threads: count);
        return;
      }
      final reply = job[5] as SendPort;
      NativeDecode? decoded;
      try {
        final data = (job[1] as TransferableTypedData).materialize();
        decoded = decodeToNative(
          data.asUint8List(),
          maxDimension: job[2] as int?,
          maxWidth: job[3] as int?,
          maxHeight: job[4] as int?,
        );
        // One copy, straight out of the native buffer: `decodeRgba` would add
        // a second one into the Dart heap (24 MB for a 3000x2000 photo).
        reply.send(<Object?>[
          id,
          decoded.width,
          decoded.height,
          TransferableTypedData.fromList(<Uint8List>[decoded.pixels]),
        ]);
      } on Object catch (error) {
        reply.send(<Object?>[id, 0, 0, '$error']);
      } finally {
        decoded?.dispose();
      }
    });
  }

  static void _onReply(List<Object?> reply) {
    final completer = _pending[reply[0] as int];
    if (completer == null || completer.isCompleted) return;
    final payload = reply[3];
    if (payload is! TransferableTypedData) {
      completer.completeError(ImageCodecException('$payload'));
      return;
    }
    completer.complete(
      RgbaImage(
        pixels: payload.materialize().asUint8List(),
        width: reply[1] as int,
        height: reply[2] as int,
      ),
    );
  }
}

/// One background isolate and the reply channel to it.
final class _Slot {
  _Slot(this.isolate, this.port) {
    _reply = ReceivePort()
      ..listen((Object? message) {
        DecodeWorkers._onReply(message as List<Object?>);
      });
  }

  final Isolate isolate;
  final SendPort port;
  late final ReceivePort _reply;
  int inFlight = 0;
  bool dead = false;

  SendPort get replyPort => _reply.sendPort;

  void close() {
    dead = true;
    _reply.close();
    isolate.kill(priority: Isolate.immediate);
  }
}
