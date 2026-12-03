import 'dart:convert';

import 'package:live_net/live_net.dart';

/// The AI endpoint's model list and a connectivity test, for the settings
/// page's two buttons.
///
/// Both use the same base URL and key the translation uses, so a working
/// test means the engine is configured with what the page shows.
final class AiModelProbe {
  /// Creates the probe.
  const new({required this.http});

  /// The app's client.
  final LiveHttp http;

  static const Duration _timeout = Duration(seconds: 12);

  static Uri _endpoint(String baseUrl, String path) =>
      Uri.parse('${baseUrl.trim().replaceAll(RegExp(r'/+$'), '')}$path');

  /// The endpoint's models, or a failure that says why.
  Future<AiProbeResult<List<String>>> models({required String baseUrl, required String key}) async {
    if (key.trim().isEmpty) return const AiProbeFailure('no API key');
    try {
      final response = await http.send(
        LiveRequest.get(
          site: 'translate',
          url: _endpoint(baseUrl, '/models'),
          headers: {'authorization': 'Bearer ${key.trim()}'},
          timeout: _timeout,
        ),
      );
      if (!response.isSuccess) return AiProbeFailure('HTTP ${response.status}: ${_snippet(response.text)}');
      final decoded = jsonDecode(response.text);
      final data = decoded is Map ? decoded['data'] : null;
      if (data is! List) return const AiProbeFailure('unexpected answer');
      final ids = [
        for (final item in data)
          if (item is Map && item['id'] is String) item['id'] as String,
      ]..sort();
      if (ids.isEmpty) return const AiProbeFailure('the endpoint lists no models');
      return AiProbeSuccess(ids);
    } on Object catch (error) {
      return AiProbeFailure('$error');
    }
  }

  /// A one-token chat request with [model]: null when it answers, else why
  /// not.
  Future<String?> test({required String baseUrl, required String key, required String model}) async {
    if (key.trim().isEmpty) return 'no API key';
    if (model.trim().isEmpty) return 'no model';
    try {
      final response = await http.send(
        LiveRequest.json(
          site: 'translate',
          url: _endpoint(baseUrl, '/chat/completions'),
          headers: {'authorization': 'Bearer ${key.trim()}'},
          timeout: _timeout,
          json: {
            'model': model.trim(),
            'max_tokens': 1,
            'temperature': 0,
            'messages': const [
              {'role': 'user', 'content': 'ping'},
            ],
          },
        ),
      );
      if (!response.isSuccess) return 'HTTP ${response.status}: ${_snippet(response.text)}';
      final decoded = jsonDecode(response.text);
      if (decoded is Map && decoded['choices'] is List) return null;
      return 'unexpected answer: ${_snippet(response.text)}';
    } on Object catch (error) {
      return '$error';
    }
  }

  static String _snippet(String text) {
    final trimmed = text.trim();
    return trimmed.length <= 160 ? trimmed : '${trimmed.substring(0, 160)}…';
  }
}

/// A probe's answer, or why it failed.
sealed class AiProbeResult<T> {
  const new();
}

/// The answer.
final class AiProbeSuccess<T> extends AiProbeResult<T> {
  /// Creates the answer.
  const new(this.value);

  /// What the endpoint said.
  final T value;
}

/// The failure.
final class AiProbeFailure<T> extends AiProbeResult<T> {
  /// Creates the failure.
  const new(this.reason);

  /// Why it failed.
  final String reason;
}
