import 'dart:async';

import 'package:live_net/live_net.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/features/translate/ai_model_probe.dart';
import 'package:pure_live/features/translate/translate_ai_endpoint.dart';
import 'package:pure_live/i18n/i18n.dart';

/// The AI endpoints list: add, rename, reorder, edit, delete, fetch models,
/// test, plus how many race at once and the batch interval.
///
/// A separate widget because the settings page was already long; it owns no
/// storage, only calls [onChanged] with the new list (the page saves).
class AiEndpointsView extends StatelessWidget {
  /// Creates the view.
  const new({
    required this.endpoints,
    required this.racers,
    required this.batchSeconds,
    required this.http,
    required this.onChanged,
    required this.onRacers,
    required this.onBatchSeconds,
    super.key,
  });

  /// The endpoints, in the user's order.
  final List<TranslateAiEndpoint> endpoints;

  /// How many translate at once.
  final int racers;

  /// Seconds per batch (0 = as they come).
  final int batchSeconds;

  /// The app's client, for the dialog's fetch/test.
  final LiveHttp http;

  /// Called with the whole new list after an edit.
  final Future<void> Function(List<TranslateAiEndpoint> endpoints) onChanged;

  /// Called with the new "at once" count.
  final Future<void> Function(int racers) onRacers;

  /// Called with the new batch interval.
  final Future<void> Function(int seconds) onBatchSeconds;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.4);
    final maxRacers = endpoints.isEmpty ? 1 : endpoints.length.clamp(1, 5);
    return Column(
      children: [
        for (final (index, endpoint) in endpoints.indexed)
          ListTile(
            key: ValueKey('translate-ai-${endpoint.id}'),
            leading: const Icon(Icons.smart_toy_outlined),
            title: Text(endpoint.name),
            subtitle: Text('${endpoint.model} · ${endpoint.baseUrl}', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: PopupMenuButton<_EndpointAction>(
              tooltip: i18n('translate_ai_more'),
              onSelected: (action) => _run(context, action, index, endpoint),
              itemBuilder: (_) => [
                PopupMenuItem(value: _EndpointAction.edit, child: Text(i18n('translate_ai_edit'))),
                PopupMenuItem(value: _EndpointAction.test, child: Text(i18n('translate_ai_test'))),
                if (index > 0) PopupMenuItem(value: _EndpointAction.up, child: Text(i18n('translate_ai_move_up'))),
                if (index < endpoints.length - 1)
                  PopupMenuItem(value: _EndpointAction.down, child: Text(i18n('translate_ai_move_down'))),
                PopupMenuItem(value: _EndpointAction.delete, child: Text(i18n('translate_ai_delete'))),
              ],
            ),
          ),
        ListTile(
          key: const ValueKey('translate-ai-add'),
          leading: const Icon(Icons.add),
          title: Text(i18n('translate_ai_add')),
          onTap: () => _edit(context, null),
        ),
        const Divider(height: 1),
        ListTile(
          title: Text(i18n('translate_ai_racers')),
          subtitle: Text(i18n('translate_ai_racers_desc'), style: hint),
          trailing: DropdownButton<int>(
            value: racers.clamp(1, maxRacers),
            items: [
              for (var value = 1; value <= maxRacers; value++) DropdownMenuItem(value: value, child: Text('$value')),
            ],
            onChanged: (value) {
              if (value != null) unawaited(onRacers(value));
            },
          ),
        ),
        ListTile(
          title: Text(i18n('translate_batch_seconds')),
          subtitle: Text(i18n('translate_batch_seconds_desc'), style: hint),
          trailing: DropdownButton<int>(
            value: const {0, 1, 2, 3, 5, 10}.contains(batchSeconds) ? batchSeconds : 1,
            items: const [
              DropdownMenuItem(value: 0, child: Text('0')),
              DropdownMenuItem(value: 1, child: Text('1')),
              DropdownMenuItem(value: 2, child: Text('2')),
              DropdownMenuItem(value: 3, child: Text('3')),
              DropdownMenuItem(value: 5, child: Text('5')),
              DropdownMenuItem(value: 10, child: Text('10')),
            ],
            onChanged: (value) {
              if (value != null) unawaited(onBatchSeconds(value));
            },
          ),
        ),
      ],
    );
  }

  Future<void> _run(BuildContext context, _EndpointAction action, int index, TranslateAiEndpoint endpoint) async {
    switch (action) {
      case _EndpointAction.edit:
        await _edit(context, endpoint);
      case _EndpointAction.test:
        await _test(context, endpoint);
      case _EndpointAction.up:
        final next = [...endpoints]
          ..removeAt(index)
          ..insert(index - 1, endpoint);
        await onChanged(next);
      case _EndpointAction.down:
        final next = [...endpoints]
          ..removeAt(index)
          ..insert(index + 1, endpoint);
        await onChanged(next);
      case _EndpointAction.delete:
        await onChanged([...endpoints]..removeAt(index));
    }
  }

  Future<void> _test(BuildContext context, TranslateAiEndpoint endpoint) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final reason = await AiModelProbe(http: http)
        .test(baseUrl: endpoint.baseUrl, key: endpoint.key, model: endpoint.model);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          reason == null
              ? i18n('translate_ai_test_ok_model', args: {'name': endpoint.name})
              : i18n('translate_ai_test_failed', args: {'reason': reason}),
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, TranslateAiEndpoint? existing) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final baseUrl = TextEditingController(text: existing?.baseUrl ?? 'https://api.openai.com/v1');
    final model = TextEditingController(text: existing?.model ?? 'gpt-4o-mini');
    final key = TextEditingController(text: existing?.key ?? '');
    final contextTokens = TextEditingController(
      text: existing == null || existing.contextTokens <= 0 ? '' : '${existing.contextTokens}',
    );
    final result = await showDialog<TranslateAiEndpoint>(
      context: context,
      builder: (dialog) {
        var fetching = false;
        var testing = false;
        var thinking = existing?.thinking ?? false;
        String? message;
        return StatefulBuilder(
          builder: (dialog, setState) => AlertDialog(
            title: Text(existing == null ? i18n('translate_ai_add') : i18n('translate_ai_edit')),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _field(name, i18n('translate_ai_name')),
                    _field(baseUrl, i18n('translate_ai_base_url')),
                    _field(key, i18n('translate_ai_key'), obscure: true),
                    _field(
                      contextTokens,
                      i18n('translate_ai_context'),
                      keyboardType: TextInputType.number,
                      hint: i18n('translate_ai_context_hint'),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(i18n('translate_ai_thinking')),
                      subtitle: Text(i18n('translate_ai_thinking_desc')),
                      value: thinking,
                      onChanged: (value) => setState(() => thinking = value),
                    ),
                    _field(
                      model,
                      i18n('translate_ai_model'),
                      suffix: TextButton(
                        onPressed: fetching
                            ? null
                            : () async {
                                setState(() => fetching = true);
                                final probe = AiModelProbe(http: http);
                                final answer = await probe.models(baseUrl: baseUrl.text, key: key.text);
                                if (!dialog.mounted) return;
                                setState(() => fetching = false);
                                switch (answer) {
                                  case AiProbeSuccess(:final value):
                                    final picked = await showDialog<String>(
                                      context: dialog,
                                      builder: (list) => AlertDialog(
                                        title: Text(i18n('translate_ai_models_title')),
                                        content: SizedBox(
                                          width: 420,
                                          height: 360,
                                          child: ListView.builder(
                                            itemCount: value.length,
                                            itemBuilder: (_, index) => ListTile(
                                              dense: true,
                                              title: Text(value[index]),
                                              onTap: () => Navigator.of(list).pop(value[index]),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                    if (picked != null) {
                                      model.text = picked;
                                      setState(() {});
                                    }
                                  case AiProbeFailure(:final reason):
                                    setState(
                                      () => message = i18n('translate_ai_models_failed', args: {'reason': reason}),
                                    );
                                }
                              },
                        child: Text(i18n('translate_ai_fetch_models')),
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        onPressed: testing
                            ? null
                            : () async {
                                setState(() {
                                  testing = true;
                                  message = null;
                                });
                                final probe = AiModelProbe(http: http);
                                final reason = await probe.test(
                                  baseUrl: baseUrl.text,
                                  key: key.text,
                                  model: model.text,
                                );
                                if (!dialog.mounted) return;
                                setState(() {
                                  testing = false;
                                  message = reason == null
                                      ? i18n('translate_ai_test_ok')
                                      : i18n('translate_ai_test_failed', args: {'reason': reason});
                                });
                              },
                        icon: const Icon(Icons.network_check, size: 18),
                        label: Text(i18n(testing ? 'translate_ai_testing' : 'translate_ai_test')),
                      ),
                    ),
                    if (message case final text?)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(text, style: Theme.of(dialog).textTheme.bodySmall),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialog).pop(), child: Text(i18n('cancel'))),
              FilledButton(
                onPressed: () {
                  final trimmedBase = baseUrl.text.trim();
                  final trimmedModel = model.text.trim();
                  if (trimmedBase.isEmpty || trimmedModel.isEmpty) return;
                  final endpoint = TranslateAiEndpoint(
                    id: existing?.id ?? TranslateAiEndpoint.newId(),
                    name: name.text.trim().isEmpty ? trimmedModel : name.text.trim(),
                    baseUrl: trimmedBase,
                    model: trimmedModel,
                    key: key.text.trim(),
                    contextTokens: int.tryParse(contextTokens.text.trim())?.clamp(0, 1 << 20) ?? 0,
                    thinking: thinking,
                  );
                  Navigator.of(dialog).pop(endpoint);
                },
                child: Text(i18n('save')),
              ),
            ],
          ),
        );
      },
    );
    if (result == null) return;
    final next = [...endpoints];
    final index = next.indexWhere((endpoint) => endpoint.id == result.id);
    if (index >= 0) {
      next[index] = result;
    } else {
      next.add(result);
    }
    await onChanged(next);
  }

  static Widget _field(
    TextEditingController controller,
    String label, {
    bool obscure = false,
    Widget? suffix,
    TextInputType? keyboardType,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextField(
      controller: controller,
      obscureText: obscure,
      autocorrect: false,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
        suffixIcon: suffix,
      ),
    ),
  );
}

enum _EndpointAction { edit, test, up, down, delete }
