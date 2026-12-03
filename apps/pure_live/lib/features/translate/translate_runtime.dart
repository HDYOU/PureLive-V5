import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/app/app_log.dart';
import 'package:pure_live/features/translate/translate_ai_endpoint.dart';
import 'package:pure_live/features/translate/translate_cache.dart';
import 'package:pure_live/features/translate/translate_engines.dart';
import 'package:pure_live/features/translate/translate_scope.dart';
import 'package:pure_live/features/translate/translate_service.dart';

/// The cache in a JSON file under the app's data folder.
final class FileTranslateCacheStore implements TranslateCacheStore {
  /// Creates the store for [file].
  const new(this.file);

  /// Where the document is kept.
  final File file;

  @override
  Future<Map<String, Object?>?> load() async {
    try {
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      return decoded is Map ? Map<String, Object?>.from(decoded) : null;
    } on Object catch (error) {
      AppLog.instance.warning('translate', 'cache unreadable: $error');
      return null;
    }
  }

  @override
  Future<void> save(Map<String, Object?> document) async {
    try {
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(jsonEncode(document), flush: true);
      await temporary.rename(file.path);
    } on Object catch (error) {
      AppLog.instance.error('translate', 'cache not saved', error);
    }
  }

  @override
  Future<void> delete() async {
    try {
      if (file.existsSync()) await file.delete();
    } on Object catch (error) {
      AppLog.instance.warning('translate', 'cache not deleted: $error');
    }
  }
}

/// The translation of one app run: the settings, the cache and the engines.
///
/// Created once by the app (the host of the widgets) and looked up by every widget
/// that shows a translatable text. The settings are read once and followed
/// through [SettingsStore.changes], so switching a scope on the settings page
/// applies without a restart; the cache is loaded once and saved by a
/// debounce after changes (a chat room would otherwise write a file per line).
final class TranslationRuntime extends ChangeNotifier {
  /// Creates the runtime; call [load] before using it.
  new({
    required this.http,
    required this.settings,
    required this.cacheStore,
    required this.persist,
    Duration retention = const Duration(days: 30),
  }) : cache = TranslateCache(retention: retention) {
    service = TranslateService(http: http, cache: cache, onPersist: _scheduleSave);
    _config = _readConfig();
    // The service starts with a disabled default config; without this it only
    // learned the user's settings on the next change, so an already-enabled
    // translation translated nothing until a switch was touched.
    service.configure(_config);
    _subscription = settings.changes.listen(_onSetting);
  }

  /// The app's client.
  final LiveHttp http;

  /// The app's settings (followed for changes).
  final SettingsStore settings;

  /// Where the cache is written.
  final TranslateCacheStore cacheStore;

  /// Whether the cache is written to [cacheStore] (tests turn it off).
  final bool persist;

  /// The answers, shared by every scope.
  final TranslateCache cache;

  /// The batching/racing service.
  late final TranslateService service;

  late TranslateConfig _config;
  StreamSubscription<Setting<Object>>? _subscription;
  Timer? _saveTimer;
  bool _loaded = false;

  /// Bumped whenever the settings change, so the widgets ask again.
  int get revision => _revision;
  int _revision = 0;

  /// What to translate and with what.
  TranslateConfig get config => _config;

  /// The engines of the current settings, for the test bench.
  TranslateEngineSettings get engineSettings => _config.engines;

  /// Whether the cache finished loading (the page's size is meaningful).
  bool get loaded => _loaded;

  /// Number of stored translations.
  int get cacheSize => cache.length;

  /// Requests, 429s and in-flight work of the last minute, for the settings.
  ValueListenable<TranslateStats> get stats => service.stats;

  /// Reads the persisted cache; safe to call once.
  Future<void> load() async {
    final document = await cacheStore.load();
    if (document != null) {
      final restored = TranslateCache.decode(document, retention: cache.retention, capacity: cache.capacity);
      cache.restoreFrom(restored);
    }
    _loaded = true;
    notifyListeners();
  }

  /// Deletes the cache, on disk too.
  Future<void> clearCache() async {
    cache.clear();
    _saveTimer?.cancel();
    await cacheStore.delete();
    notifyListeners();
  }

  /// Reads the settings now.
  TranslateConfig _readConfig() => TranslateConfig(
    enabled: settings.get(Settings.translateEnabled),
    scopes: {
      if (settings.get(Settings.translateDanmaku)) TranslateScope.danmaku,
      if (settings.get(Settings.translateTitle)) TranslateScope.title,
      if (settings.get(Settings.translateAnnouncement)) TranslateScope.announcement,
      if (settings.get(Settings.translateIntroduction)) TranslateScope.introduction,
      if (settings.get(Settings.translateCategory)) TranslateScope.category,
    },
    engines: TranslateEngineSettings(
      aiEndpoints: TranslateAiEndpoints.decode(settings.get(Settings.translateAiEndpoints)),
      aiRacers: settings.get(Settings.translateAiRacers),
      batchSeconds: settings.get(Settings.translateBatchSeconds),
      aiBaseUrl: settings.get(Settings.translateAiBaseUrl),
      aiModel: settings.get(Settings.translateAiModel),
      aiKey: settings.get(Settings.translateAiKey),
      deeplKey: settings.get(Settings.translateDeeplKey),
      google: settings.get(Settings.translateGoogle),
      bing: settings.get(Settings.translateBing),
      tranSmart: settings.get(Settings.translateTranSmart),
    ),
  );

  static final Set<String> _keys = {
    Settings.translateEnabled.key,
    Settings.translateDanmaku.key,
    Settings.translateTitle.key,
    Settings.translateAnnouncement.key,
    Settings.translateIntroduction.key,
    Settings.translateCategory.key,
    Settings.translateAiBaseUrl.key,
    Settings.translateAiModel.key,
    Settings.translateAiKey.key,
    Settings.translateAiEndpoints.key,
    Settings.translateAiRacers.key,
    Settings.translateBatchSeconds.key,
    Settings.translateDeeplKey.key,
    Settings.translateGoogle.key,
    Settings.translateBing.key,
    Settings.translateTranSmart.key,
  };

  void _onSetting(Setting<Object> setting) {
    if (!_keys.contains(setting.key)) return;
    _config = _readConfig();
    _revision++;
    service.configure(_config);
    notifyListeners();
  }

  void _scheduleSave() {
    if (!persist) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), saveNow);
  }

  /// Writes the cache now.
  Future<void> saveNow() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (cache.isEmpty) {
      await cacheStore.delete();
      return;
    }
    await cacheStore.save(cache.toJson());
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _saveTimer?.cancel();
    if (persist) unawaited(saveNow());
    super.dispose();
  }
}
