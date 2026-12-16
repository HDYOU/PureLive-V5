import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:live_image_codec/src/animation_handle.dart';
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
  /// Job kinds of the worker protocol.
  static const int _kindStill = 0;
  static const int _kindAnimation = 1;
  static const int _kindAuto = 2;
  static const int _kindOpen = 3;
  static const int _kindAutoOpen = 4;
  static const int _kindConfigure = -1;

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
  static final Map<int, Completer<Object>> _pending =
      <int, Completer<Object>>{};

  /// Kind of each pending job, so a reply can be turned into the right type
  /// when two kinds share a payload shape (an open handle).
  static final Map<int, int> _pendingKind = <int, int>{};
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
    final completer = Completer<Object>();
    _pending[id] = completer;
    _pendingKind[id] = _kindStill;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      _kindStill,
      TransferableTypedData.fromList(<Uint8List>[bytes]),
      maxDimension,
      maxWidth,
      maxHeight,
      slot.replyPort,
    ]);
    try {
      return await completer.future as RgbaImage;
    } finally {
      _pending.remove(id);
      _pendingKind.remove(id);
      slot.inFlight--;
    }
  }

  /// Decodes every frame of a GIF/APNG on a worker; falls back to the calling
  /// isolate when no worker can be started or [workers] is `0`.
  static Future<RustAnimation> decodeAnimation(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) async {
    final slot = await _pick();
    if (slot == null) {
      return RustImageDecoder.decodeAnimation(
        bytes,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    }
    final id = _nextId++;
    final completer = Completer<Object>();
    _pending[id] = completer;
    _pendingKind[id] = _kindAnimation;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      _kindAnimation,
      TransferableTypedData.fromList(<Uint8List>[bytes]),
      maxWidth,
      maxHeight,
      slot.replyPort,
    ]);
    try {
      return await completer.future as RustAnimation;
    } finally {
      _pending.remove(id);
      _pendingKind.remove(id);
      slot.inFlight--;
    }
  }

  /// Decodes [bytes] as whatever they are — a still picture or an animation —
  /// in one job, so the caller does not have to guess from the URL.
  ///
  /// Returns an [RgbaImage] or a [RustAnimation].
  static Future<Object> decodeAny(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) async {
    final slot = await _pick();
    if (slot == null) {
      return RustImageDecoder.isAnimation(bytes)
          ? RustImageDecoder.decodeAnimation(
              bytes,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            )
          : RustImageDecoder.decodeRgba(
              bytes,
              maxDimension: maxDimension,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            );
    }
    final id = _nextId++;
    final completer = Completer<Object>();
    _pending[id] = completer;
    _pendingKind[id] = _kindAuto;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      _kindAuto,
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
      _pendingKind.remove(id);
      slot.inFlight--;
    }
  }

  /// Decodes every frame of an animation on a worker and leaves them there,
  /// behind a handle.
  ///
  /// The frames stay in the native library's heap, which the whole process
  /// shares, so the handle is valid on the calling isolate. Returns `null` when
  /// the bytes are not an animation, or when the decoder already holds its
  /// ceiling of animation bytes.
  static Future<OpenedAnimation?> openAnimation(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) async {
    final slot = await _pick();
    // No worker: the caller opens inline, so the handle it gets back is the
    // one it will close.
    if (slot == null) return null;
    final id = _nextId++;
    final completer = Completer<Object>();
    _pending[id] = completer;
    _pendingKind[id] = _kindOpen;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      _kindOpen,
      TransferableTypedData.fromList(<Uint8List>[bytes]),
      maxWidth,
      maxHeight,
      slot.replyPort,
    ]);
    try {
      return await completer.future as OpenedAnimation?;
    } finally {
      _pending.remove(id);
      _pendingKind.remove(id);
      slot.inFlight--;
    }
  }

  /// Decides what [bytes] are in one job and leaves an animation behind a
  /// handle instead of copying its frames here.
  ///
  /// Returns a [RustAnimationHandle] or an [RgbaImage]; the caller uploads
  /// either. This is what an image widget wants: the frames stay in the
  /// library's heap, the widget asks for one at a time, and nothing per frame
  /// reaches the Dart heap or `ImageCache`'s books.
  static Future<Object> decodeAnyToHandle(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) async {
    final slot = await _pick();
    if (slot == null) {
      final handle = RustAnimationHandle.open(
        bytes,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
      if (handle != null) return handle;
      // An animation the handle refused (the decoder's held-bytes ceiling is
      // reached) still animates: it just costs Dart-heap frames this once.
      if (RustImageDecoder.isAnimation(bytes)) {
        return DecodedAnimation(
          RustImageDecoder.decodeAnimation(
            bytes,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
          ),
        );
      }
      return RustImageDecoder.decodeRgba(
        bytes,
        maxDimension: maxDimension,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    }
    final id = _nextId++;
    final completer = Completer<Object>();
    _pending[id] = completer;
    _pendingKind[id] = _kindAutoOpen;
    slot.inFlight++;
    slot.port.send(<Object?>[
      id,
      _kindAutoOpen,
      TransferableTypedData.fromList(<Uint8List>[bytes]),
      maxDimension,
      maxWidth,
      maxHeight,
      slot.replyPort,
    ]);
    try {
      final result = await completer.future;
      return result is RustAnimation ? DecodedAnimation(result) : result;
    } finally {
      _pending.remove(id);
      _pendingKind.remove(id);
      slot.inFlight--;
    }
  }

  /// Applies a Rust thread count to the workers already running and to the
  /// ones started later.
  static void configure({int threads = 0}) {
    _threads = threads;
    for (final slot in _slots) {
      slot.port.send(<Object?>[_kindConfigure, threads]);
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
    final pending = List<Completer<Object>>.of(_pending.values);
    _pending.clear();
    _pendingKind.clear();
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
  /// arrives.
  ///
  /// A job is `[id, kind, ...]`; the reply is `[id, kind, ...]` too, so the
  /// caller can tell a still from an animation without guessing at the shape
  /// of the payload.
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
      final kind = job[1] as int;
      if (kind == _kindConfigure) {
        final count = id;
        if (count > 0) RustImageDecoder.configure(threads: count);
        return;
      }
      if (kind == _kindAutoOpen) {
        final reply = job[6] as SendPort;
        try {
          final data = (job[2] as TransferableTypedData).materialize();
          final bytes = data.asUint8List();
          final opened = openAnimationRaw(
            bytes,
            maxWidth: job[4] as int?,
            maxHeight: job[5] as int?,
          );
          if (opened != null) {
            reply.send(<Object?>[
              id,
              _kindOpen,
              opened.handle,
              opened.frames,
              opened.width,
              opened.height,
            ]);
            return;
          }
          if (RustImageDecoder.isAnimation(bytes)) {
            // The handle was refused (the decoder holds its ceiling of
            // animation bytes), so fall back to a whole sequence.
            final animation = RustImageDecoder.decodeAnimation(
              bytes,
              maxWidth: job[4] as int?,
              maxHeight: job[5] as int?,
            );
            reply.send(<Object?>[
              id,
              _kindAnimation,
              animation.width,
              animation.height,
              <TransferableTypedData>[
                for (final frame in animation.frames)
                  TransferableTypedData.fromList(<Uint8List>[frame.pixels]),
              ],
              <int>[
                for (final frame in animation.frames)
                  frame.delay.inMilliseconds,
              ],
            ]);
            return;
          }
          final decoded = decodeToNative(
            bytes,
            maxDimension: job[3] as int?,
            maxWidth: job[4] as int?,
            maxHeight: job[5] as int?,
          );
          try {
            reply.send(<Object?>[
              id,
              _kindStill,
              decoded.width,
              decoded.height,
              TransferableTypedData.fromList(<Uint8List>[decoded.pixels]),
            ]);
          } finally {
            decoded.dispose();
          }
        } on Object catch (error) {
          reply.send(<Object?>[id, _kindOpen, error]);
        }
        return;
      }
      if (kind == _kindOpen) {
        final reply = job[5] as SendPort;
        try {
          final data = (job[2] as TransferableTypedData).materialize();
          final opened = openAnimationRaw(
            data.asUint8List(),
            maxWidth: job[3] as int?,
            maxHeight: job[4] as int?,
          );
          if (opened == null) {
            reply.send(<Object?>[id, _kindOpen, null]);
          } else {
            reply.send(<Object?>[
              id,
              _kindOpen,
              opened.handle,
              opened.frames,
              opened.width,
              opened.height,
            ]);
          }
        } on Object catch (error) {
          reply.send(<Object?>[id, _kindOpen, error]);
        }
        return;
      }
      if (kind == _kindAnimation || kind == _kindAuto) {
        // An auto job carries one more field (the still size), so its reply
        // port sits one slot further along.
        final reply = (kind == _kindAuto ? job[6] : job[5]) as SendPort;
        try {
          final data = (job[2] as TransferableTypedData).materialize();
          final bytes = data.asUint8List();
          if (kind == _kindAuto && !RustImageDecoder.isAnimation(bytes)) {
            // Not an animation after all: answer with the still job's shape.
            final decoded = decodeToNative(
              bytes,
              maxDimension: job[3] as int?,
              maxWidth: job[4] as int?,
              maxHeight: job[5] as int?,
            );
            try {
              reply.send(<Object?>[
                id,
                _kindStill,
                decoded.width,
                decoded.height,
                TransferableTypedData.fromList(<Uint8List>[decoded.pixels]),
              ]);
            } finally {
              decoded.dispose();
            }
            return;
          }
          final animation = RustImageDecoder.decodeAnimation(
            bytes,
            maxWidth: job[3] as int?,
            maxHeight: job[4] as int?,
          );
          reply.send(<Object?>[
            id,
            _kindAnimation,
            animation.width,
            animation.height,
            <TransferableTypedData>[
              for (final frame in animation.frames)
                TransferableTypedData.fromList(<Uint8List>[frame.pixels]),
            ],
            <int>[
              for (final frame in animation.frames) frame.delay.inMilliseconds,
            ],
          ]);
        } on Object catch (error) {
          reply.send(<Object?>[id, _kindAnimation, 0, 0, '$error', <int>[]]);
        }
        return;
      }
      final reply = job[6] as SendPort;
      NativeDecode? decoded;
      try {
        final data = (job[2] as TransferableTypedData).materialize();
        decoded = decodeToNative(
          data.asUint8List(),
          maxDimension: job[3] as int?,
          maxWidth: job[4] as int?,
          maxHeight: job[5] as int?,
        );
        // One copy, straight out of the native buffer: `decodeRgba` would add
        // a second one into the Dart heap (24 MB for a 3000x2000 photo).
        reply.send(<Object?>[
          id,
          _kindStill,
          decoded.width,
          decoded.height,
          TransferableTypedData.fromList(<Uint8List>[decoded.pixels]),
        ]);
      } on Object catch (error) {
        reply.send(<Object?>[id, _kindStill, 0, 0, '$error']);
      } finally {
        decoded?.dispose();
      }
    });
  }

  static void _onReply(List<Object?> reply) {
    final completer = _pending[reply[0] as int];
    if (completer == null || completer.isCompleted) return;
    if (reply[1] as int == _kindOpen) {
      final payload = reply[2];
      if (payload is! int) {
        completer.completeError(
          payload is Object
              ? ImageCodecException('$payload')
              : const ImageCodecException('open failed'),
        );
        return;
      }
      final opened = OpenedAnimation(
        handle: payload,
        frames: reply[3] as int,
        width: reply[4] as int,
        height: reply[5] as int,
      );
      completer.complete(
        _pendingKind[reply[0] as int] == _kindAutoOpen
            ? opened.toHandle()
            : opened,
      );
      return;
    }
    if (reply[1] as int == _kindAnimation) {
      final payload = reply[4];
      if (payload is! List<Object?>) {
        completer.completeError(ImageCodecException('$payload'));
        return;
      }
      final encoded = payload.cast<TransferableTypedData>();
      final delays = (reply[5] as List<Object?>).cast<int>();
      completer.complete(
        RustAnimation(
          width: reply[2] as int,
          height: reply[3] as int,
          frames: List<AnimationFrame>.generate(
            encoded.length,
            (index) => AnimationFrame(
              pixels: encoded[index].materialize().asUint8List(),
              delay: Duration(milliseconds: delays[index]),
            ),
            growable: false,
          ),
        ),
      );
      return;
    }
    final payload = reply[4];
    if (payload is! TransferableTypedData) {
      completer.completeError(ImageCodecException('$payload'));
      return;
    }
    completer.complete(
      RgbaImage(
        pixels: payload.materialize().asUint8List(),
        width: reply[2] as int,
        height: reply[3] as int,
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
