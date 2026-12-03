/// One AI endpoint the translation can use: a name the user gives it, and
/// the OpenAI-compatible URL, model and key.
final class TranslateAiEndpoint {
  /// Creates an endpoint.
  const new({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    required this.key,
    this.contextTokens = 0,
    this.thinking = false,
  });

  /// Reads one stored endpoint; null when the entry is not one.
  static TranslateAiEndpoint? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final baseUrl = value['baseUrl'];
    final model = value['model'];
    if (id is! String || id.isEmpty || baseUrl is! String || model is! String) return null;
    return TranslateAiEndpoint(
      id: id,
      name: value['name'] is String && (value['name'] as String).trim().isNotEmpty
          ? (value['name'] as String).trim()
          : model,
      baseUrl: baseUrl,
      model: model,
      key: value['key'] is String ? value['key'] as String : '',
      contextTokens: value['contextTokens'] is int ? value['contextTokens'] as int : 0,
      thinking: value['thinking'] == true,
    );
  }

  /// A stable id (the settings page's list keys and the log).
  final String id;

  /// The name the user gave it ("主模型", "备用").
  final String name;

  /// The OpenAI-compatible base URL.
  final String baseUrl;

  /// The model id sent in the body.
  final String model;

  /// Its API key.
  final String key;

  /// The model's context window in tokens; 0 uses the model's own default.
  /// A batch that would not fit is sent in several requests.
  final int contextTokens;

  /// Whether the model may think before it answers (a request's
  /// `enable_thinking`; models that do not support it ignore the field).
  final bool thinking;

  /// Whether it has everything a request needs.
  bool get configured => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && key.trim().isNotEmpty;

  /// A copy with some fields replaced.
  TranslateAiEndpoint copyWith({
    String? id,
    String? name,
    String? baseUrl,
    String? model,
    String? key,
    int? contextTokens,
    bool? thinking,
  }) => TranslateAiEndpoint(
    id: id ?? this.id,
    name: name ?? this.name,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    key: key ?? this.key,
    contextTokens: contextTokens ?? this.contextTokens,
    thinking: thinking ?? this.thinking,
  );

  /// The stored shape.
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'model': model,
    'key': key,
    'contextTokens': contextTokens,
    'thinking': thinking,
  };

  /// A new endpoint's id (time plus a counter suffix is enough for one app).
  static String newId() => 'ai-${DateTime.now().microsecondsSinceEpoch}';
}

/// The endpoints stored in [Map] form (`{'items': [...]}`).
abstract final class TranslateAiEndpoints {
  /// Reads [document]'s endpoints; bad entries are skipped.
  static List<TranslateAiEndpoint> decode(Map<String, Object?>? document) {
    final items = document?['items'];
    if (items is! List) return const [];
    return [for (final item in items) ?TranslateAiEndpoint.fromJson(item)];
  }

  /// The document to store.
  static Map<String, Object?> encode(List<TranslateAiEndpoint> endpoints) => {
    'items': [for (final endpoint in endpoints) endpoint.toJson()],
  };
}
