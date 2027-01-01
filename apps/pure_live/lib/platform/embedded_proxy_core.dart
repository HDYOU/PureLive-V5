import 'package:live_proxy/live_proxy.dart';

/// A process-wide, in-process proxy core that exposes loopback HTTP proxies and a
/// Clash-compatible REST controller to the app.
///
/// Two implementations exist: `EmbeddedSingBoxController` (`libpurelive_singbox.so`,
/// the legacy Go `pl_box_*` ABI) and `EmbeddedConcordController`
/// (`libpurelive_concord.so`, the `pl_concord_*` rename of concord's JSON-RPC session ABI).
abstract interface class EmbeddedProxyCore {
  /// True only when the packaged core and its complete ABI are available.
  bool get isSupported;

  /// Why [isSupported] is false (path tried + failure), or null when it is true.
  String? get unsupportedReason;

  /// Starts a new session and returns its authenticated, bucket-aware bridge.
  Future<ClashApiBridgeDriver> start(
    List<ProxyNode> nodes, {
    Map<SiteRoutingBucket, String> initialSelections = const {},
  });

  /// Stops the active core after any pending startup or readiness check.
  Future<void> stop();
}
