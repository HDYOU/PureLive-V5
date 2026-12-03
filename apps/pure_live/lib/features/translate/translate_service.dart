import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:live_net/live_net.dart';
import 'package:pure_live/app/app_log.dart';
import 'package:pure_live/features/translate/translate_cache.dart';
import 'package:pure_live/features/translate/translate_engines.dart';
import 'package:pure_live/features/translate/translate_language.dart';
import 'package:pure_live/features/translate/translate_scope.dart';

/// What the app translates and with which engines.
final class TranslateConfig {
  /// Creates the config.
  const new({
    this.enabled = false,
    this.scopes = const {TranslateScope.danmaku, TranslateScope.title, TranslateScope.announcement},
    this.engines = const TranslateEngineSettings(),
  });

  /// The master switch.
  final bool enabled;

  /// The scopes switched on.
  final Set<TranslateScope> scopes;

  /// The engines.
  final TranslateEngineSettings engines;

  /// Whether [scope] is translated.
  bool allows(TranslateScope scope) => enabled && scopes.contains(scope);
}

/// What the settings page shows about the last minute of traffic.
final class TranslateStats {
  /// Creates the snapshot.
  const new({this.requests = 0, this.rateLimited = 0, this.inFlightBatches = 0, this.inFlightRequests = 0});

  /// Requests started in the last minute.
  final int requests;

  /// Of those, how many answered 429.
  final int rateLimited;

  /// Batches out right now (0 or 1).
  final int inFlightBatches;

  /// Single engine requests out right now.
  final int inFlightRequests;
}

/// One engine's health, so a broken engine stops costing a request per batch.
final class _EngineHealth {
  int failures = 0;
  DateTime? quietUntil;

  /// An AI endpoint quieted by a failure must pass one small probe before it
  /// translates again (the requirement's recovery check).
  bool needsProbe = false;
}

/// Translates batches through racing engines, remembering answers.
///
/// The requests are the point of this class: the same text is deduplicated
/// while it is in flight, many one-line calls (a busy chat) are collected
/// into one batch per engine, answers are cached (and the cache survives
/// runs), and an engine that failed twice is skipped for five minutes instead
/// of being asked again and again.
final class TranslateService {
  /// Creates the service.
  new({required this.http, required this.cache, required this.onPersist});

  /// Where answers are remembered.
  final TranslateCache cache;

  /// Called when the cache changed enough to be worth saving.
  final void Function() onPersist;

  /// The client, settings, and engine instances.
  final LiveHttp http;

  /// What is translated, and with what.
  TranslateConfig config = const TranslateConfig();
  List<TranslateEngine> _engineList = const [];
  final Map<String, _EngineHealth> _engines = {};

  static const int _batchLimit = 20;
  static const Duration _quietTime = Duration(minutes: 5);

  /// The last minute of traffic, for the settings page.
  final ValueNotifier<TranslateStats> stats = ValueNotifier(const TranslateStats());
  final List<DateTime> _requestLog = [];
  final List<DateTime> _rateLimitLog = [];
  int _inFlightRequests = 0;
  final Map<String, int> _pendingPriority = {};

  /// Seconds per batch: 0 is "as they come" (still one event-loop turn, so
  /// the same line's duplicates and a burst arriving together share a
  /// request); the setting defaults to one second.
  Duration get _batchWindow =>
      config.engines.batchSeconds <= 0 ? Duration.zero : Duration(seconds: config.engines.batchSeconds);

  final Map<String, List<Completer<String?>>> _pending = {};
  Timer? _flush;

  /// One batch at a time: a second batch starts only when the previous one
  /// answered. Without this a 1-second interval against a slow endpoint
  /// piled requests up (the provider answered 429 "max connections reached").
  bool _batchRunning = false;

  /// The most lines waiting; beyond it the oldest go untranslated (a room
  /// faster than the engines must not grow without bound).
  static const int _backlogLimit = 300;

  /// Replaces the config and drops the engine instances when the engine
  /// settings changed.
  void configure(TranslateConfig next) {
    final enginesChanged = next.engines != config.engines;
    config = next;
    if (enginesChanged || _engineList.isEmpty) _engineList = next.engines.engines(http);
  }

  /// [text]'s translation for [scope], or null when it is off, already the
  /// target, or not worth a request.
  Future<String?> translate(String text, TranslateScope scope) {
    if (!config.allows(scope)) return Future.value();
    if (!isTranslatable(text) || isTargetLanguage(text)) return Future.value();
    final cached = cache.get(text, translateTarget);
    if (cached != null) return Future.value(cached);
    if (_pending.length >= _backlogLimit && !_pending.containsKey(text)) {
      // Drop the least important line, not the oldest one: titles and notices
      // are one-off and rare, a busy chat is not.
      var victim = _pending.keys.first;
      var lowest = _pendingPriority[victim] ?? 0;
      for (final key in _pending.keys) {
        final priority = _pendingPriority[key] ?? 0;
        if (priority < lowest) {
          victim = key;
          lowest = priority;
        }
      }
      _pendingPriority.remove(victim);
      for (final waiter in _pending.remove(victim) ?? const <Completer<String?>>[]) {
        waiter.complete(null);
      }
    }
    final completer = Completer<String?>();
    (_pending[text] ??= []).add(completer);
    _pendingPriority[text] = _priority(scope);
    _flush ??= Timer(_batchWindow, _flushPending);
    return completer.future;
  }

  /// [texts]' translations for [scope], in order.
  Future<List<String?>> translateAll(List<String> texts, TranslateScope scope) =>
      Future.wait([for (final text in texts) translate(text, scope)]);

  void _flushPending() {
    _flush = null;
    if (!config.enabled) {
      // The switch went off with lines waiting: answer them with nothing
      // rather than keeping their pages waiting.
      for (final waiters in _pending.values) {
        for (final waiter in waiters) {
          waiter.complete(null);
        }
      }
      _pending.clear();
      _pendingPriority.clear();
      return;
    }
    final batch = <String>[];
    final waiters = <String, List<Completer<String?>>>{};
    // Titles, notices and introductions first: one-off, and a slow model
    // should not spend them on a chat backlog.
    final ordered = _pending.keys.toList()..sort((a, b) => _pendingPriority[b]! - _pendingPriority[a]!);
    for (final key in ordered) {
      if (batch.length >= _batchLimit) break;
      batch.add(key);
      waiters[key] = _pending.remove(key)!;
      _pendingPriority.remove(key);
    }
    if (batch.isEmpty) return;
    if (_batchRunning) {
      // The previous batch is still out; the lines wait here and the next
      // flush merges them into one bigger request.
      return;
    }
    _batchRunning = true;
    _publishStats();
    unawaited(_translateBatch(batch, waiters));
  }

  Future<void> _translateBatch(List<String> texts, Map<String, List<Completer<String?>>> waiters) async {
    try {
      await _runBatch(texts, waiters);
    } finally {
      _batchRunning = false;
      _publishStats();
      if (_pending.isNotEmpty && _flush == null) _flush = Timer(_batchWindow, _flushPending);
    }
  }

  Future<void> _runBatch(List<String> texts, Map<String, List<Completer<String?>>> waiters) async {
    final answers = await _race(texts);
    for (var i = 0; i < texts.length; i++) {
      final text = texts[i];
      final translated = answers[i];
      if (translated != null) {
        cache.put(text, translateTarget, translated);
        onPersist();
      }
      for (final waiter in waiters[text] ?? const <Completer<String?>>[]) {
        waiter.complete(translated);
      }
    }
  }

  /// Runs the engines, first full answer wins; the others fill gaps.
  ///
  /// Only [TranslateEngineSettings.aiRacers] AI endpoints start at once; a
  /// timed-out one hands its slot to the next endpoint in the user's order
  /// (the rotation). The free endpoints race alongside. An AI endpoint that
  /// failed rests for five minutes and must pass a one-token probe before it
  /// is used again; the slower TranSmart starts after a short delay only when
  /// nothing answered yet.
  Future<List<String?>> _race(List<String> texts) async {
    final results = List<String?>.filled(texts.length, null);
    var remaining = texts.length;
    final completers = <TranslateEngine, Completer<List<String?>>>{};
    final engines = _healthy();
    if (engines.isEmpty) {
      AppLog.instance.warning('translate', 'no engine is configured or all are resting');
      return results;
    }
    final aiEngines = [
      for (final engine in engines)
        if (engine is AiTranslateEngine) engine,
    ];
    final slots = config.engines.aiRacers.clamp(1, aiEngines.isEmpty ? 1 : aiEngines.length);
    final pendingAi = aiEngines.skip(slots).toList();
    void startNextAi() {
      if (pendingAi.isEmpty) return;
      final next = pendingAi.removeAt(0);
      AppLog.instance.warning('translate', 'AI ${next.label} takes the slot of a failed endpoint');
      _start(next, texts, completers, onFailed: startNextAi);
    }

    final slowStart = Timer(const Duration(milliseconds: 900), () {
      for (final engine in engines.where((engine) => engine.id == 'transmart')) {
        _start(engine, texts, completers);
      }
    });
    for (final engine in aiEngines.take(slots)) {
      _start(engine, texts, completers, onFailed: startNextAi);
    }
    for (final engine in engines.where((engine) => engine is! AiTranslateEngine && engine.id != 'transmart')) {
      _start(engine, texts, completers);
    }
    // Longer than one engine's timeout, so a timed-out AI can hand its slot
    // to the next endpoint before the batch gives up.
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (remaining > 0 && DateTime.now().isBefore(deadline) && completers.isNotEmpty) {
      final finished = await Future.any<Object?>([
        for (final completer in completers.values) completer.future,
        Future<void>.delayed(const Duration(milliseconds: 100)),
      ]);
      if (finished is! List<String?>) continue;
      for (var i = 0; i < texts.length; i++) {
        if (results[i] == null && finished[i] != null) {
          results[i] = finished[i];
          remaining--;
        }
      }
      completers.removeWhere((_, value) => value.isCompleted);
    }
    slowStart.cancel();
    if (remaining > 0) {
      AppLog.instance.warning('translate', 'a batch of ${texts.length} lines kept $remaining untranslated');
    }
    return results;
  }

  void _start(
    TranslateEngine engine,
    List<String> texts,
    Map<TranslateEngine, Completer<List<String?>>> completers, {
    void Function()? onFailed,
  }) {
    if (completers.containsKey(engine)) return;
    final completer = Completer<List<String?>>();
    completers[engine] = completer;
    final counted = engine is AiTranslateEngine;
    if (counted) {
      _inFlightRequests++;
      _requestLog.add(DateTime.now());
      _publishStats();
    }
    unawaited(() async {
      try {
        if (engine is AiTranslateEngine) {
          final health = _engines[engine.id];
          if (health != null && health.needsProbe) {
            final ok = await engine.probe();
            if (!ok) {
              health
                ..quietUntil = DateTime.now().add(_quietTime)
                ..failures = health.failures + 1;
              AppLog.instance.warning(
                'translate',
                'AI ${engine.label} failed its recovery probe; quiet another 5 minutes',
              );
              if (!completer.isCompleted) completer.complete(List<String?>.filled(texts.length, null));
              onFailed?.call();
              return;
            }
            health.needsProbe = false;
            AppLog.instance.info('translate', 'AI ${engine.label} passed its recovery probe');
          }
        }
        final answer = await engine.translate(texts, _sourceOf(texts));
        if (answer.length != texts.length) throw TranslateFailure(engine.id, 'wrong answer length');
        _engineAnswer(engine, success: true);
        if (!completer.isCompleted) completer.complete(answer);
      } on Object catch (error) {
        final retryAfter = error is TranslateFailure ? error.retryAfter : null;
        if ('$error'.contains('429')) _rateLimitLog.add(DateTime.now());
        _engineAnswer(engine, success: false, reason: '$error', retryAfter: retryAfter);
        AppLog.instance.warning('translate', '${_label(engine)} failed: $error');
        if (!completer.isCompleted) completer.complete(List<String?>.filled(texts.length, null));
        if (engine is AiTranslateEngine) onFailed?.call();
      } finally {
        if (counted) {
          _inFlightRequests--;
          _publishStats();
        }
      }
    }());
  }

  String _label(TranslateEngine engine) => engine is AiTranslateEngine ? 'AI ${engine.label}' : engine.id;

  List<TranslateEngine> _healthy() {
    final now = DateTime.now();
    return [
      for (final engine in _engineList)
        if (!(_engines[engine.id]?.quietUntil?.isAfter(now) ?? false)) engine,
    ];
  }

  void _engineAnswer(TranslateEngine engine, {required bool success, String? reason, Duration? retryAfter}) {
    final health = _engines.putIfAbsent(engine.id, _EngineHealth.new);
    if (success) {
      health
        ..failures = 0
        ..quietUntil = null
        ..needsProbe = false;
      return;
    }
    health.failures++;
    if (engine is AiTranslateEngine) {
      final rateLimited = (reason ?? '').contains('429');
      final backoff = rateLimited
          ? (retryAfter ?? Duration(seconds: 30 * (1 << (health.failures - 1).clamp(0, 4))))
          : _quietTime;
      final wait = Duration(seconds: backoff.inSeconds.clamp(1, 300));
      health
        ..quietUntil = DateTime.now().add(wait)
        ..needsProbe = true;
      AppLog.instance.warning(
        'translate',
        'AI ${engine.label} rested ${wait.inSeconds}s after ${rateLimited ? '429' : 'a failure'}: '
            '${reason ?? 'timeout'}',
      );
      return;
    }
    if (health.failures >= 2) {
      health.quietUntil = DateTime.now().add(_quietTime);
      AppLog.instance.warning('translate', '${engine.id} rested 5 minutes after ${health.failures} failures');
    }
  }

  int _priority(TranslateScope scope) => switch (scope) {
    TranslateScope.title || TranslateScope.announcement || TranslateScope.introduction => 3,
    TranslateScope.category => 2,
    TranslateScope.danmaku => 1,
  };

  void _publishStats() {
    final now = DateTime.now();
    final minuteAgo = now.subtract(const Duration(minutes: 1));
    _requestLog.removeWhere((at) => at.isBefore(minuteAgo));
    _rateLimitLog.removeWhere((at) => at.isBefore(minuteAgo));
    stats.value = TranslateStats(
      requests: _requestLog.length,
      rateLimited: _rateLimitLog.length,
      inFlightBatches: _batchRunning ? 1 : 0,
      inFlightRequests: _inFlightRequests,
    );
  }

  /// The batch's dominant script, for engines that want a source language.
  TranslateLanguage _sourceOf(List<String> texts) {
    for (final text in texts) {
      final language = detectLanguage(text);
      if (language != TranslateLanguage.none && language != TranslateLanguage.latin) return language;
    }
    return TranslateLanguage.latin;
  }
}
