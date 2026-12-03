/// The things the app translates, one switch each on the translation page.
enum TranslateScope {
  /// Chat and danmaku messages.
  danmaku('translate_scope_danmaku'),

  /// The room's title.
  title('translate_scope_title'),

  /// The streamer's announcement.
  announcement('translate_scope_announcement'),

  /// The room's introduction.
  introduction('translate_scope_introduction'),

  /// The room's category and area names.
  category('translate_scope_category');

  new(this.labelKey);

  /// The switch's translation key.
  final String labelKey;
}
