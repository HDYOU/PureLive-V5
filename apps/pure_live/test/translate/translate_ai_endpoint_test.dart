import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/features/translate/translate_ai_endpoint.dart';
import 'package:pure_live/features/translate/translate_engines.dart';

void main() {
  test('an endpoint keeps its context and thinking through storage', () {
    const endpoint = TranslateAiEndpoint(
      id: 'a',
      name: 'main',
      baseUrl: 'https://example.com/v1',
      model: 'm',
      key: 'k',
      contextTokens: 8192,
      thinking: true,
    );
    final restored = TranslateAiEndpoint.fromJson(endpoint.toJson())!;
    expect(restored.contextTokens, 8192);
    expect(restored.thinking, isTrue);
  });

  test('an endpoint without the new fields still loads', () {
    final restored = TranslateAiEndpoint.fromJson({
      'id': 'a',
      'baseUrl': 'https://example.com/v1',
      'model': 'm',
      'key': 'k',
    })!;
    expect(restored.contextTokens, 0);
    expect(restored.thinking, isFalse);
  });

  test('a batch bigger than the context is split, one line stays whole', () {
    final texts = ['a' * 4000, 'b' * 4000, 'c'];
    final chunks = AiTranslateEngine.chunks(texts, 2048);
    expect(chunks.length, greaterThan(1));
    expect(chunks.expand((chunk) => chunk).toList(), texts);
  });

  test('the body is never streaming and only asks for thinking when on', () {
    const off = TranslateAiEndpoint(id: 'a', name: 'a', baseUrl: 'u', model: 'm', key: 'k');
    const on = TranslateAiEndpoint(id: 'a', name: 'a', baseUrl: 'u', model: 'm', key: 'k', thinking: true);
    expect(AiTranslateEngine.requestBody(off, ['x'])['stream'], isFalse);
    expect(AiTranslateEngine.requestBody(off, ['x']).containsKey('enable_thinking'), isFalse);
    expect(AiTranslateEngine.requestBody(on, ['x'])['enable_thinking'], isTrue);
    expect(AiTranslateEngine.requestBody(on, ['x'])['stream'], isFalse);
  });
}
