/// What a text is written in, as far as the translation needs to know it.
///
/// This is not a language detector: it counts scripts, and it only has to
/// answer two questions — is this already the target (Simplified Chinese),
/// and what should the engines be told the source is. Latin text is left to
/// the engines' own detection, which is better than a guess here.
enum TranslateLanguage {
  /// Han characters only: Chinese.
  chinese('zh'),

  /// Kana, with or without Han.
  japanese('ja'),

  /// Hangul.
  korean('ko'),

  /// Cyrillic.
  russian('ru'),

  /// Thai.
  thai('th'),

  /// Arabic script.
  arabic('ar'),

  /// Latin (or anything else the counters do not know).
  latin('en'),

  /// Nothing to translate: numbers, punctuation, emotes only.
  none('');

  new(this.code);

  /// The code the engines take (`zh`, `ja`, ...; '' for [none]).
  final String code;
}

/// A rough language of [text], by the scripts it is written in.
///
/// Han characters alone are read as Chinese: the app translates to Simplified
/// Chinese, and a Simplified or Traditional Chinese message must not be sent
/// to an engine (the requirement's "简体中文到简体中文跳过").
TranslateLanguage detectLanguage(String text) {
  var han = 0;
  var kana = 0;
  var hangul = 0;
  var cyrillic = 0;
  var thai = 0;
  var arabic = 0;
  var latin = 0;
  for (final rune in text.runes) {
    if (rune >= 0x4E00 && rune <= 0x9FFF) {
      han++;
    } else if (rune >= 0x3400 && rune <= 0x4DBF) {
      han++;
    } else if ((rune >= 0x3040 && rune <= 0x30FF) || (rune >= 0x31F0 && rune <= 0x31FF)) {
      kana++;
    } else if ((rune >= 0xAC00 && rune <= 0xD7AF) ||
        (rune >= 0x1100 && rune <= 0x11FF) ||
        (rune >= 0x3130 && rune <= 0x318F)) {
      hangul++;
    } else if (rune >= 0x0400 && rune <= 0x04FF) {
      cyrillic++;
    } else if (rune >= 0x0E00 && rune <= 0x0E7F) {
      thai++;
    } else if ((rune >= 0x0600 && rune <= 0x06FF) || (rune >= 0x0750 && rune <= 0x077F)) {
      arabic++;
    } else if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A) || (rune >= 0xC0 && rune <= 0x24F)) {
      latin++;
    }
  }
  if (kana > 0) return TranslateLanguage.japanese;
  if (hangul > 0) return TranslateLanguage.korean;
  if (han > 0) return TranslateLanguage.chinese;
  if (cyrillic > 0) return TranslateLanguage.russian;
  if (thai > 0) return TranslateLanguage.thai;
  if (arabic > 0) return TranslateLanguage.arabic;
  if (latin > 0) return TranslateLanguage.latin;
  return TranslateLanguage.none;
}

/// Whether [text] is worth a request at all.
///
/// Numbers, punctuation, emotes and a lone "6"/"233" are not: sending them
/// would spend a request and a cache entry to get the same string back.
bool isTranslatable(String text) {
  final trimmed = text.trim();
  if (trimmed.length < 2) return false;
  if (RegExp(r'^\p{N}+$', unicode: true).hasMatch(trimmed)) return false;
  final letters = RegExp(r'\p{L}', unicode: true).allMatches(trimmed).length;
  // A message that is one repeated token ("666666", "哈哈哈哈") reads the same
  // in any language.
  return letters >= 2 && trimmed.runes.toSet().length >= 2;
}

/// Whether [text] is already the translation target (`zh-Hans`), so no engine
/// is asked (and the cache is not spent on it).
bool isTargetLanguage(String text) => detectLanguage(text) == TranslateLanguage.chinese;
