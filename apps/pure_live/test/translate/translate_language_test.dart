import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/features/translate/translate_language.dart';

void main() {
  test('Simplified and Traditional Chinese are the target and skipped', () {
    expect(detectLanguage('今天天气不错'), TranslateLanguage.chinese);
    expect(isTargetLanguage('今天天氣不錯'), isTrue);
    expect(isTargetLanguage('hello'), isFalse);
    expect(isTargetLanguage('世界'), isTrue);
  });

  test('scripts are told apart', () {
    expect(detectLanguage('こんにちは'), TranslateLanguage.japanese);
    expect(detectLanguage('안녕하세요'), TranslateLanguage.korean);
    expect(detectLanguage('Привет'), TranslateLanguage.russian);
    expect(detectLanguage('สวัสดี'), TranslateLanguage.thai);
    expect(detectLanguage('hello'), TranslateLanguage.latin);
    expect(detectLanguage('666'), TranslateLanguage.none);
  });

  test('numbers, punctuation and repeated tokens cost no request', () {
    expect(isTranslatable('666'), isFalse);
    expect(isTranslatable('233333'), isFalse);
    expect(isTranslatable('哈哈哈哈'), isFalse);
    expect(isTranslatable('ok'), isTrue);
    expect(isTranslatable('hello'), isTrue);
    expect(isTranslatable('안녕'), isTrue);
  });
}
