import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pure_live/features/translate/translate_scope.dart';
import 'package:pure_live/features/translate/translation_host_scope.dart';

/// The translation of [text], under it, in a quieter style.
///
/// Nothing is shown while the translation is unknown, when the scope is off,
/// or when the answer is the text itself: the original is already there. The
/// widget asks once per text and runtime, and the service batches the asks.
class TranslatedText extends StatefulWidget {
  /// Creates the line.
  const new(this.text, {required this.scope, this.style, this.maxLines = 3, this.textAlign, super.key});

  /// The original text.
  final String text;

  /// What is being translated (the switch that must be on).
  final TranslateScope scope;

  /// The style; the theme's small body, dimmed, by default.
  final TextStyle? style;

  /// The most lines; the rest is cut.
  final int maxLines;

  /// The alignment.
  final TextAlign? textAlign;

  @override
  State<TranslatedText> createState() => _TranslatedTextState();
}

class _TranslatedTextState extends State<TranslatedText> {
  String? _translation;
  String? _asked;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ask();
  }

  @override
  void didUpdateWidget(TranslatedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.scope != widget.scope) {
      _translation = null;
      _ask();
    }
  }

  void _ask() {
    final runtime = TranslationHost.maybeOf(context);
    if (runtime == null) return;
    final generation = ++_generation;
    final key = '${identityHashCode(runtime)}:${runtime.revision}:${widget.scope.name}:${widget.text}';
    if (_asked == key) return;
    _asked = key;
    if (!runtime.config.allows(widget.scope)) {
      _translation = null;
      return;
    }
    unawaited(() async {
      final translated = await runtime.service.translate(widget.text, widget.scope);
      if (!mounted || generation != _generation) return;
      final value = translated == null || translated.trim() == widget.text.trim() ? null : translated.trim();
      if (value != _translation) setState(() => _translation = value);
    }());
  }

  @override
  Widget build(BuildContext context) {
    final translation = _translation;
    if (translation == null) return const SizedBox.shrink();
    final theme = DefaultTextStyle.of(context).style;
    return Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Text(
        translation,
        maxLines: widget.maxLines,
        overflow: TextOverflow.ellipsis,
        textAlign: widget.textAlign,
        style:
            widget.style ??
            theme.copyWith(fontSize: (theme.fontSize ?? 14) * 0.82, color: theme.color?.withValues(alpha: 0.72)),
      ),
    );
  }
}
