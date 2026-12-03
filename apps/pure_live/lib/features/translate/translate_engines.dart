import 'dart:async';
import 'dart:convert';

import 'package:live_net/live_net.dart';
import 'package:pure_live/features/translate/translate_ai_endpoint.dart';
import 'package:pure_live/features/translate/translate_language.dart';

/// The engines' target: Simplified Chinese, the app's own words.
const String translateTarget = 'zh-Hans';

/// How long any one engine may take before the race moves on without it.
const Duration engineTimeout = Duration(seconds: 10);

/// An engine that could not answer.
final class TranslateFailure implements Exception {
  /// Creates the failure.
  const new(this.engine, this.reason, {this.retryAfter});

  /// The engine's id.
  final String engine;

  /// What went wrong, for the log.
  final String reason;

  /// The server's `Retry-After`, when it sent one (429s do).
  final Duration? retryAfter;

  @override
  String toString() => 'TranslateFailure($engine): $reason';
}

/// One translation service (an AI model, or a free engine).
abstract interface class TranslateEngine {
  /// The id shown in the log and the settings.
  String get id;

  /// Translates [texts] into [translateTarget], in order; null for a text
  /// the engine could not translate is allowed (the caller falls back to the
  /// original for that text only).
  ///
  /// [source] is the script [detectLanguage] saw; engines that detect
  /// themselves may ignore it.
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source);
}

/// What the engines are configured with (the settings page writes these).
final class TranslateEngineSettings {
  /// Creates the settings.
  const new({
    this.aiEndpoints = const [],
    this.aiRacers = 1,
    this.batchSeconds = 1,
    this.aiBaseUrl = 'https://api.openai.com/v1',
    this.aiModel = 'gpt-4o-mini',
    this.aiKey = '',
    this.deeplKey = '',
    this.google = true,
    this.bing = true,
    this.tranSmart = false,
  });

  /// An OpenAI-compatible endpoint's base URL.
  final String aiBaseUrl;

  /// The model name sent to it.
  final String aiModel;

  /// Its API key; empty turns the AI engine off.
  final String aiKey;

  /// DeepL's API key; empty turns it off.
  final String deeplKey;

  /// Whether to race Google's free endpoint.
  final bool google;

  /// Whether to race Bing's (Edge's) free endpoint.
  final bool bing;

  /// Whether to race Tencent TranSmart's free endpoint.
  final bool tranSmart;

  /// The user's AI endpoints, in order.
  final List<TranslateAiEndpoint> aiEndpoints;

  /// How many AI endpoints are asked at once.
  final int aiRacers;

  /// Seconds per batch; 0 sends lines as they come.
  final int batchSeconds;

  /// The endpoints with everything a request needs: the list's, or the
  /// legacy single endpoint (the settings before the list existed).
  List<TranslateAiEndpoint> get usableAiEndpoints {
    final configured = [
      for (final endpoint in aiEndpoints)
        if (endpoint.configured) endpoint,
    ];
    if (configured.isNotEmpty) return configured;
    if (aiKey.trim().isNotEmpty && aiModel.trim().isNotEmpty && aiBaseUrl.trim().isNotEmpty) {
      return [
        TranslateAiEndpoint(
          id: 'legacy',
          name: aiModel.trim(),
          baseUrl: aiBaseUrl.trim(),
          model: aiModel.trim(),
          key: aiKey.trim(),
        ),
      ];
    }
    return const [];
  }

  /// Whether an AI endpoint has what it needs.
  bool get aiConfigured => usableAiEndpoints.isNotEmpty;

  /// Whether any engine is on.
  bool get any => aiConfigured || deeplKey.trim().isNotEmpty || google || bing || tranSmart;

  /// The engines to race, in the order the log lists them.
  List<TranslateEngine> engines(LiveHttp http) => [
    for (final endpoint in usableAiEndpoints) AiTranslateEngine(http: http, endpoint: endpoint),
    if (deeplKey.trim().isNotEmpty) DeeplTranslateEngine(http: http, key: deeplKey),
    if (google) GoogleTranslateEngine(http: http),
    if (bing) BingTranslateEngine(http: http),
    if (tranSmart) TranSmartTranslateEngine(http: http),
  ];
}

/// A rough token count: one per CJK/symbol rune, four Latin characters per
/// token. Used only to keep a batch inside a configured context window.
int estimateTokens(String text) {
  var wide = 0;
  var narrow = 0;
  for (final rune in text.runes) {
    if (rune >= 0x2E80) {
      wide++;
    } else {
      narrow++;
    }
  }
  return wide + (narrow / 4).ceil();
}

/// The shared request/parse helpers of the engines.
abstract final class TranslateHttp {
  /// Sends [request] through [http] and returns its JSON body.
  static Future<Object?> sendJson(LiveHttp http, LiveRequest request, String engine) async {
    final LiveResponse response;
    try {
      response = await http.send(request);
    } on Object catch (error) {
      throw TranslateFailure(engine, 'request failed: $error');
    }
    if (!response.isSuccess) {
      throw TranslateFailure(engine, 'HTTP ${response.status}', retryAfter: _retryAfter(response));
    }
    try {
      return response.json;
    } on FormatException {
      throw TranslateFailure(engine, 'not JSON');
    }
  }

  /// Cuts a model answer down to the JSON it wrapped in prose or fences.
  static Object? looseJson(String content, String engine) {
    final text = content.trim();
    for (final candidate in [
      text,
      if (text.contains('[')) text.substring(text.indexOf('['), text.lastIndexOf(']') + 1),
    ]) {
      try {
        return jsonDecode(candidate);
      } on FormatException {
        continue;
      }
    }
    throw TranslateFailure(engine, 'the model did not answer with JSON');
  }

  /// A string from a response field, trimmed, or null.
  static String? textOf(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// The answers in a list of strings; null for each missing or non-string
  /// entry.
  static List<String?> strings(List<Object?> json) => [for (final value in json) _trimmed(value)];

  static String? _trimmed(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Duration? _retryAfter(LiveResponse response) {
    final value = response.header('retry-after')?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = int.tryParse(value);
    if (seconds != null) return Duration(seconds: seconds);
    try {
      final at = DateTime.parse(value);
      final wait = at.difference(DateTime.now());
      return wait.isNegative ? null : wait;
    } on FormatException {
      return null;
    }
  }

  /// A GET [url] with a browser-like user agent some free endpoints require.
  static LiveRequest get(String url, {Map<String, Object?> query = const {}, Duration timeout = engineTimeout}) =>
      LiveRequest.get(
        site: 'translate',
        url: Uri.parse(url),
        query: query,
        headers: const {'user-agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36'},
        timeout: timeout,
      );
}

/// One connection per API key: several endpoints sharing a key (or one key
/// raced through [TranslateEngineSettings.aiRacers]) must not open several
/// connections at once (the provider answers 429 "max connections reached").
abstract final class TranslateKeyGate {
  static final Map<String, Completer<void>> _tails = {};

  /// Waits for [key]'s turn; release the lease when the request is done.
  static Future<TranslateKeyLease> acquire(String key) async {
    final normalized = key.trim();
    while (true) {
      final tail = _tails[normalized];
      if (tail == null) break;
      await tail.future;
    }
    final completer = Completer<void>();
    _tails[normalized] = completer;
    return TranslateKeyLease(normalized, completer);
  }
}

/// A held [TranslateKeyGate] slot.
final class TranslateKeyLease {
  /// Creates the lease.
  const new(this._key, this._completer);

  final String _key;
  final Completer<void> _completer;

  /// Frees the slot for the next request of the same key.
  void release() {
    if (identical(TranslateKeyGate._tails[_key], _completer)) TranslateKeyGate._tails.remove(_key);
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// An OpenAI-compatible chat endpoint. The whole batch goes in one request
/// as a JSON array, so ten chat lines cost one HTTP request, not ten.
final class AiTranslateEngine implements TranslateEngine {
  /// Creates the engine of one [endpoint].
  const new({required this.http, required this.endpoint});

  /// The app's HTTP client (proxy and logging included).
  final LiveHttp http;

  /// The endpoint, model and key.
  final TranslateAiEndpoint endpoint;

  @override
  String get id => 'ai:${endpoint.id}';

  /// The endpoint's display name, for the log.
  String get label => endpoint.name;

  /// One small chat request: whether the endpoint answers at all, the
  /// recovery check after a timeout.
  Future<bool> probe() async {
    final lease = await TranslateKeyGate.acquire(endpoint.key);
    try {
      final response = await http.send(
        LiveRequest.json(
          site: 'translate',
          url: Uri.parse('${endpoint.baseUrl.trim().replaceAll(RegExp(r'/+$'), '')}/chat/completions'),
          headers: {'authorization': 'Bearer ${endpoint.key.trim()}'},
          timeout: engineTimeout,
          json: {
            'model': endpoint.model.trim(),
            'max_tokens': 1,
            'temperature': 0,
            'stream': false,
            if (endpoint.thinking) 'enable_thinking': true,
            'messages': const [
              {'role': 'user', 'content': 'ping'},
            ],
          },
        ),
      );
      return response.isSuccess;
    } on Object {
      return false;
    } finally {
      lease.release();
    }
  }

  /// The instruction every AI endpoint gets; the test bench shows it.
  static const String systemPrompt =
      'You translate live-stream chat into Simplified Chinese. Keep names, numbers, emotes and '
      'URLs as they are; translate every line. Answer only with a JSON array of strings, one per '
      'input line, in the same order.';

  /// The request body of [texts] for [endpoint]: one batch, stream off, and
  /// thinking only when the endpoint asked for it (a field other providers
  /// ignore or reject).
  static Map<String, Object?> requestBody(TranslateAiEndpoint endpoint, List<String> texts) => {
    'model': endpoint.model.trim(),
    'temperature': 0,
    'stream': false,
    if (endpoint.thinking) 'enable_thinking': true,
    'messages': [
      const {'role': 'system', 'content': systemPrompt},
      {'role': 'user', 'content': jsonEncode(texts)},
    ],
  };

  /// Splits [texts] so each request stays inside [contextTokens]; one line
  /// always stays whole (it cannot be split without shifting the answer).
  static List<List<String>> chunks(List<String> texts, int contextTokens) {
    if (contextTokens <= 0) return [texts];
    final budget = contextTokens > 1200 ? contextTokens - 1024 : contextTokens;
    final chunks = <List<String>>[];
    var current = <String>[];
    var used = 0;
    for (final text in texts) {
      final cost = estimateTokens(text);
      if (current.isNotEmpty && used + cost > budget) {
        chunks.add(current);
        current = <String>[];
        used = 0;
      }
      current.add(text);
      used += cost;
    }
    if (current.isNotEmpty) chunks.add(current);
    return chunks;
  }

  @override
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source) async {
    final lease = await TranslateKeyGate.acquire(endpoint.key);
    try {
      final answers = <String?>[];
      for (final chunk in chunks(texts, endpoint.contextTokens)) {
        answers.addAll(await _translateChunk(chunk));
      }
      return answers;
    } finally {
      lease.release();
    }
  }

  Future<List<String?>> _translateChunk(List<String> texts) async {
    final base = endpoint.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final url = Uri.parse('$base/chat/completions');
    final json = await TranslateHttp.sendJson(
      http,
      LiveRequest.json(
        site: 'translate',
        url: url,
        headers: {'authorization': 'Bearer ${endpoint.key.trim()}'},
        timeout: engineTimeout,
        json: requestBody(endpoint, texts),
      ),
      id,
    );
    final choices = json is Map ? json['choices'] : null;
    final content = choices is List && choices.isNotEmpty && choices.first is Map
        ? TranslateHttp.textOf(
            (choices.first as Map)['message'] is Map ? ((choices.first as Map)['message'] as Map)['content'] : null,
          )
        : null;
    if (content == null) throw TranslateFailure(id, 'the answer has no content');
    final parsed = TranslateHttp.looseJson(content, id);
    if (parsed is! List || parsed.length != texts.length) {
      throw TranslateFailure(id, 'the answer is not ${texts.length} strings');
    }
    return TranslateHttp.strings(parsed);
  }
}

/// DeepL's free/pro API: one request for the whole batch (`text` repeated).
final class DeeplTranslateEngine implements TranslateEngine {
  /// Creates the engine.
  const new({required this.http, required this.key});

  /// The HTTP client.
  final LiveHttp http;

  /// The API key.
  final String key;

  @override
  String get id => 'deepl';

  @override
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source) async {
    final json = await TranslateHttp.sendJson(
      http,
      LiveRequest.form(
        site: 'translate',
        url: Uri.parse('https://api-free.deepl.com/v2/translate'),
        fields: {'auth_key': key.trim(), 'target_lang': 'ZH', 'text': texts.join('\n\u0000')},
        timeout: engineTimeout,
      ),
      id,
    );
    final translations = json is Map ? json['translations'] : null;
    if (translations is! List || translations.isEmpty) throw const TranslateFailure('deepl', 'no translations');
    // DeepL keeps a joined text joined; only a single-text answer is used
    // here, because splitting a joined answer would shift the lines.
    if (texts.length > 1) throw const TranslateFailure('deepl', 'joined answers are not split');
    final first = translations.first;
    final text = first is Map ? TranslateHttp.textOf(first['text']) : null;
    return [text];
  }
}

/// Google's free endpoint (the one the web page uses, no key).
final class GoogleTranslateEngine implements TranslateEngine {
  /// Creates the engine.
  const new({required this.http});

  /// The HTTP client.
  final LiveHttp http;

  @override
  String get id => 'google';

  @override
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source) async {
    final json = await TranslateHttp.sendJson(
      http,
      TranslateHttp.get(
        'https://translate.googleapis.com/translate_a/single',
        query: {'client': 'gtx', 'sl': 'auto', 'tl': 'zh-CN', 'dt': 't', 'q': texts},
      ),
      id,
    );
    if (json is! List) throw const TranslateFailure('google', 'unexpected answer');
    // One q: [[[translated, original, ...], ...], ...]; several q: a list
    // of those, in order.
    final perText = texts.length > 1 && json.length == texts.length && json.every((item) => item is List)
        ? json
        : [json];
    return [
      for (final item in perText)
        if (item is List && item.isNotEmpty && item.first is List && (item.first as List).isNotEmpty)
          TranslateHttp.textOf((item.first as List).first),
    ];
  }
}

/// Bing's (Edge's) free endpoint: a token, cached until it expires, then one
/// translate request per batch.
final class BingTranslateEngine implements TranslateEngine {
  /// Creates the engine.
  new({required this.http});

  /// The HTTP client.
  final LiveHttp http;

  String? _token;
  DateTime _tokenAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  String get id => 'bing';

  Future<String> _authToken() async {
    final token = _token;
    // Edge's token lasts ten minutes; five is safe and keeps one token for
    // many batches (the whole point of caching it).
    if (token != null && DateTime.now().difference(_tokenAt) < const Duration(minutes: 5)) return token;
    final json = await TranslateHttp.sendJson(http, TranslateHttp.get('https://edge.microsoft.com/translate/auth'), id);
    final fresh = json is String ? TranslateHttp.textOf(json) : null;
    if (fresh == null) throw const TranslateFailure('bing', 'no auth token');
    _token = fresh;
    _tokenAt = DateTime.now();
    return fresh;
  }

  @override
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source) async {
    final token = await _authToken();
    final json = await TranslateHttp.sendJson(
      http,
      LiveRequest.json(
        site: 'translate',
        url: Uri.parse('https://api-edge.cognitive.microsofttranslator.com/translate?api-version=3.0&to=zh-Hans'),
        headers: {'authorization': 'Bearer $token'},
        timeout: engineTimeout,
        json: [
          for (final text in texts) {'Text': text},
        ],
      ),
      id,
    );
    if (json is! List || json.length != texts.length) throw const TranslateFailure('bing', 'unexpected answer');
    return [
      for (final item in json)
        if (item is Map && item['translations'] is List && (item['translations'] as List).isNotEmpty)
          TranslateHttp.textOf(((item['translations'] as List).first as Map?)?['text'])
        else
          null,
    ];
  }
}

/// Tencent's TranSmart free endpoint (the one the web page calls).
final class TranSmartTranslateEngine implements TranslateEngine {
  /// Creates the engine.
  const new({required this.http});

  /// The HTTP client.
  final LiveHttp http;

  @override
  String get id => 'transmart';

  @override
  Future<List<String?>> translate(List<String> texts, TranslateLanguage source) async {
    final json = await TranslateHttp.sendJson(
      http,
      LiveRequest.json(
        site: 'translate',
        url: Uri.parse('https://transmart.qq.com/api/imt'),
        headers: const {
          'origin': 'https://transmart.qq.com',
          'referer': 'https://transmart.qq.com/',
          'user-agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36',
        },
        timeout: engineTimeout,
        json: {
          'header': const {'fn': 'auto_translation', 'client_key': 'browser-chrome-110.0.0-Mac OS'},
          'type': 'plain',
          'model_category': 'normal',
          'source': {'lang': source == TranslateLanguage.chinese ? 'zh' : 'auto', 'text_list': texts},
          'target': const {'lang': 'zh'},
        },
      ),
      id,
    );
    final translated = json is Map ? json['auto_translation'] : null;
    if (translated is! List || translated.length != texts.length) {
      throw const TranslateFailure('transmart', 'unexpected answer');
    }
    return TranslateHttp.strings(translated);
  }
}
