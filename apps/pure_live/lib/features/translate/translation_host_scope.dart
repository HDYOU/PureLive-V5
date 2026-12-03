import 'package:flutter/widgets.dart';
import 'package:pure_live/features/translate/translate_runtime.dart';

/// Hands the app's [TranslationRuntime] to the widgets that translate.
///
/// An inherited widget, not a provider: the chat list builds thousands of
/// lines and its tests build it without a `ProviderScope`, so a missing host
/// simply means "no translation" there.
class TranslationHost extends InheritedNotifier<TranslationRuntime> {
  /// Creates the host.
  const new({required TranslationRuntime runtime, required super.child, super.key}) : super(notifier: runtime);

  /// The runtime above [context], or null (tests, the first frame).
  static TranslationRuntime? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TranslationHost>()?.notifier;
}

/// Short lookup for the settings page.
abstract final class TranslationHostScope {
  /// The host's runtime; throws when the app is not wrapped (a bug).
  static TranslationRuntime of(BuildContext context) {
    final runtime = TranslationHost.maybeOf(context);
    assert(runtime != null, 'TranslationHost missing');
    return runtime!;
  }
}
