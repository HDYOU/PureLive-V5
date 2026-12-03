import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_net/live_net.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/translate/translate_engines.dart';
import 'package:pure_live/features/translate/translate_language.dart';
import 'package:pure_live/features/translate/translation_host_scope.dart';
import 'package:pure_live/i18n/i18n.dart';

/// 设置 → 翻译 → 翻译测试台: the prompt and the behaviour of every configured
/// engine for one custom text, without touching the live room.
class TranslationTestPage extends ConsumerStatefulWidget {
  /// Creates the page.
  const new({super.key});

  @override
  ConsumerState<TranslationTestPage> createState() => _TranslationTestPageState();
}

final class _TestResult {
  const new({required this.ok, required this.milliseconds, this.lines = const [], this.error});

  final bool ok;
  final int milliseconds;
  final List<String?> lines;
  final String? error;
}

class _TranslationTestPageState extends ConsumerState<TranslationTestPage> {
  final TextEditingController _text = TextEditingController(text: 'Hello world\n早上好');
  final Map<String, _TestResult> _results = {};
  bool _running = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  List<String> get _lines => [
    for (final line in _text.text.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  Future<void> _run() async {
    final runtime = TranslationHostScope.of(context);
    final http = ref.read(appServicesProvider).http;
    final engines = runtime.config.engines.engines(http);
    final lines = _lines;
    if (lines.isEmpty) return;
    setState(() {
      _running = true;
      _results.clear();
    });
    await Future.wait([
      for (final engine in engines)
        () async {
          final watch = Stopwatch()..start();
          try {
            final answer = await engine.translate(lines, detectLanguage(lines.join(' ')));
            if (answer.length != lines.length) {
              throw TranslateFailure(engine.id, 'the answer is not ${lines.length} lines');
            }
            _results[engine.id] = _TestResult(ok: true, milliseconds: watch.elapsedMilliseconds, lines: answer);
          } on Object catch (error) {
            _results[engine.id] = _TestResult(ok: false, milliseconds: watch.elapsedMilliseconds, error: '$error');
          }
        }(),
    ]);
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final runtime = TranslationHostScope.of(context);
    final http = ref.read(appServicesProvider).http;
    final engines = runtime.config.engines.engines(http);
    return Scaffold(
      appBar: settingsPageAppBar(context, title: i18n('translate_test_title')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          TextField(
            controller: _text,
            minLines: 3,
            maxLines: 8,
            decoration: InputDecoration(
              labelText: i18n('translate_test_text'),
              hintText: i18n('translate_test_text_hint'),
              border: const OutlineInputBorder(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Text(
              i18n('translate_test_desc'),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: _running ? null : _run,
              icon: const Icon(Icons.play_arrow),
              label: Text(i18n(_running ? 'translate_test_running' : 'translate_test_run')),
            ),
          ),
          if (engines.isEmpty)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(i18n('translate_test_no_engines'))),
          for (final engine in engines) _engineCard(engine, http),
        ],
      ),
    );
  }

  Widget _engineCard(TranslateEngine engine, LiveHttp http) {
    final result = _results[engine.id];
    final endpoint = engine is AiTranslateEngine ? engine.endpoint : null;
    final lines = _lines;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(engine is AiTranslateEngine ? engine.label : engine.id),
            subtitle: Text(
              endpoint == null
                  ? engine.id
                  : '${endpoint.model} · ${endpoint.baseUrl} · '
                        '${endpoint.contextTokens <= 0 ? i18n('translate_test_context_default') : '${endpoint.contextTokens} tokens'}',
            ),
            trailing: Text(
              endpoint == null ? 'stream: false' : 'thinking: ${endpoint.thinking} · stream: false',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (endpoint != null && lines.isNotEmpty)
            ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              title: Text(i18n('translate_test_prompt')),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              children: [
                SelectableText(
                  const JsonEncoder.withIndent('  ').convert(AiTranslateEngine.requestBody(endpoint, lines)),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
            ),
          if (result case final outcome?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    outcome.ok
                        ? i18n('translate_test_ok', args: {'ms': '${outcome.milliseconds}'})
                        : i18n('translate_test_failed', args: {'ms': '${outcome.milliseconds}'}),
                    style: TextStyle(
                      color: outcome.ok ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (outcome.error case final error?)
                    SelectableText(error)
                  else
                    for (final line in outcome.lines) SelectableText(line ?? i18n('translate_test_empty')),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
