import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/translate/ai_endpoints_view.dart';
import 'package:pure_live/features/translate/translate_ai_endpoint.dart';
import 'package:pure_live/features/translate/translate_scope.dart';
import 'package:pure_live/features/translate/translate_service.dart';
import 'package:pure_live/features/translate/translation_host_scope.dart';
import 'package:pure_live/features/translate/translation_test_page.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/route_args.dart';

/// 设置 → 翻译: the master switch, the scopes, the engines and the cache.
///
/// A separate page like the local interaction settings, so the translation
/// work stays out of the overview's files: the overview only gained one
/// entry (the translation section).
class TranslationSettingsPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const new({this.route, this.onBack, super.key});

  /// How the page was opened.
  final RouteArgs? route;

  /// Returns to the overview after an embedded page becomes narrow.
  final VoidCallback? onBack;

  @override
  ConsumerState<TranslationSettingsPage> createState() => _TranslationSettingsPageState();
}

class _TranslationSettingsPageState extends ConsumerState<TranslationSettingsPage> {
  late final SettingsStore _settings = ref.read(appServicesProvider).store.settings;
  late final _deeplKey = TextEditingController(text: _settings.get(Settings.translateDeeplKey));
  StreamSubscription<Setting<Object>>? _changes;
  List<TranslateAiEndpoint> get _endpoints => TranslateAiEndpoints.decode(_settings.get(Settings.translateAiEndpoints));

  static const Set<String> _keys = {
    'translateEnabled',
    'translateDanmaku',
    'translateTitle',
    'translateAnnouncement',
    'translateIntroduction',
    'translateCategory',
    'translateAiBaseUrl',
    'translateAiModel',
    'translateAiKey',
    'translateAiEndpoints',
    'translateAiRacers',
    'translateBatchSeconds',
    'translateDeeplKey',
    'translateGoogle',
    'translateBing',
    'translateTranSmart',
  };

  /// The page before the list kept one AI endpoint in three fields; the
  /// first open turns it into a one-item list (the settings are then the
  /// list's, one place to edit).
  Future<void> _migrateLegacyAi() async {
    if (_endpoints.isNotEmpty) return;
    final key = _settings.get(Settings.translateAiKey).trim();
    if (key.isEmpty) return;
    final endpoint = TranslateAiEndpoint(
      id: TranslateAiEndpoint.newId(),
      name: _settings.get(Settings.translateAiModel).trim(),
      baseUrl: _settings.get(Settings.translateAiBaseUrl).trim(),
      model: _settings.get(Settings.translateAiModel).trim(),
      key: key,
    );
    await _save(Settings.translateAiEndpoints, TranslateAiEndpoints.encode([endpoint]));
  }

  @override
  void initState() {
    super.initState();
    unawaited(_migrateLegacyAi());
    _changes = _settings.changes.listen((setting) {
      if (_keys.contains(setting.key) && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    _deeplKey.dispose();
    super.dispose();
  }

  Future<void> _save(Setting<Object> setting, Object value) => _settings.setAll({setting: value});

  @override
  Widget build(BuildContext context) {
    final embedded = SettingsPane.of(context);
    final runtime = TranslationHostScope.of(context);
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4);
    return Scaffold(
      appBar: settingsPageAppBar(context, onBack: widget.onBack, title: i18n('translate_settings')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(embedded ? 24 : 16, embedded ? 0 : 12, embedded ? 24 : 16, 32),
        children: [
          _Card(
            children: [
              SwitchListTile(
                title: Text(i18n('translate_enabled')),
                subtitle: Text(i18n('translate_enabled_desc')),
                value: _settings.get(Settings.translateEnabled),
                onChanged: (value) => _save(Settings.translateEnabled, value),
              ),
            ],
          ),
          _Title(i18n('translate_scopes')),
          _Card(
            children: [
              for (final scope in TranslateScope.values)
                SwitchListTile(
                  title: Text(i18n(scope.labelKey)),
                  value: switch (scope) {
                    TranslateScope.danmaku => _settings.get(Settings.translateDanmaku),
                    TranslateScope.title => _settings.get(Settings.translateTitle),
                    TranslateScope.announcement => _settings.get(Settings.translateAnnouncement),
                    TranslateScope.introduction => _settings.get(Settings.translateIntroduction),
                    TranslateScope.category => _settings.get(Settings.translateCategory),
                  },
                  onChanged: (value) => _save(_settingOf(scope), value),
                ),
            ],
          ),
          _Title(i18n('translate_engines')),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(i18n('translate_engines_desc'), style: hint),
          ),
          _Card(
            children: [
              AiEndpointsView(
                endpoints: _endpoints,
                racers: _settings.get(Settings.translateAiRacers),
                batchSeconds: _settings.get(Settings.translateBatchSeconds),
                http: ref.read(appServicesProvider).http,
                onChanged: (endpoints) => _save(Settings.translateAiEndpoints, TranslateAiEndpoints.encode(endpoints)),
                onRacers: (value) => _save(Settings.translateAiRacers, value),
                onBatchSeconds: (value) => _save(Settings.translateBatchSeconds, value),
              ),
              _TextField(
                controller: _deeplKey,
                label: i18n('translate_deepl_key'),
                obscure: true,
                onSubmitted: (value) => _save(Settings.translateDeeplKey, value.trim()),
              ),
              SwitchListTile(
                title: Text(i18n('translate_google')),
                value: _settings.get(Settings.translateGoogle),
                onChanged: (value) => _save(Settings.translateGoogle, value),
              ),
              SwitchListTile(
                title: Text(i18n('translate_bing')),
                value: _settings.get(Settings.translateBing),
                onChanged: (value) => _save(Settings.translateBing, value),
              ),
              SwitchListTile(
                title: Text(i18n('translate_transmart')),
                subtitle: Text(i18n('translate_transmart_desc')),
                value: _settings.get(Settings.translateTranSmart),
                onChanged: (value) => _save(Settings.translateTranSmart, value),
              ),
            ],
          ),
          ListTile(
            leading: const Icon(Icons.science_outlined),
            title: Text(i18n('translate_test_title')),
            subtitle: Text(i18n('translate_test_entry_desc')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TranslationTestPage())),
          ),
          _Title(i18n('translate_stats')),
          _Card(
            children: [
              ValueListenableBuilder<TranslateStats>(
                valueListenable: runtime.stats,
                builder: (context, stats, _) => Column(
                  children: [
                    ListTile(title: Text(i18n('translate_stats_requests')), trailing: Text('${stats.requests}')),
                    ListTile(title: Text(i18n('translate_stats_rate_limited')), trailing: Text('${stats.rateLimited}')),
                    ListTile(
                      title: Text(i18n('translate_stats_in_flight')),
                      trailing: Text('${stats.inFlightBatches}/${stats.inFlightRequests}'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(i18n('translate_stats_desc'), style: hint),
              ),
            ],
          ),
          _Title(i18n('translate_cache')),
          _Card(
            children: [
              ListTile(title: Text(i18n('translate_cache_size')), trailing: Text('${runtime.cacheSize}')),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(i18n('translate_cache_desc'), style: hint),
              ),
              ListTile(
                title: Text(i18n('translate_cache_clear')),
                trailing: const Icon(Icons.delete_outline),
                onTap: () async {
                  await runtime.clearCache();
                  if (context.mounted) setState(() {});
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  static Setting<Object> _settingOf(TranslateScope scope) => switch (scope) {
    TranslateScope.danmaku => Settings.translateDanmaku,
    TranslateScope.title => Settings.translateTitle,
    TranslateScope.announcement => Settings.translateAnnouncement,
    TranslateScope.introduction => Settings.translateIntroduction,
    TranslateScope.category => Settings.translateCategory,
  };
}

/// The narrow styles the page uses (the overview's cards, with the page's
/// own look).
class _Card extends StatelessWidget {
  const new({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    clipBehavior: Clip.antiAlias,
    child: Column(children: children),
  );
}

class _Title extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 18, 8, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _TextField extends StatelessWidget {
  const new({required this.controller, required this.label, this.obscure = false, this.onSubmitted});

  final TextEditingController controller;
  final String label;
  final bool obscure;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: TextField(
      controller: controller,
      obscureText: obscure,
      autocorrect: false,
      onSubmitted: onSubmitted,
      // A field left without Enter (a tap on another row, the back button)
      // still saves: the old page only saved on submit, which read as "the
      // setting did not apply".
      onTapOutside: (_) {
        FocusManager.instance.primaryFocus?.unfocus();
        onSubmitted?.call(controller.text);
      },
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
    ),
  );
}
