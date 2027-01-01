import 'package:live_proxy/src/engine/site_routing_defaults.dart';
import 'package:live_proxy/src/models/proxy_node.dart';

/// Builds a deterministic, zero-TUN loopback-only **Clash profile** for the embedded
/// `concord` core (`cargo build -p concord-android` → `libconcord.so`).
///
/// Mapping against the legacy sing-box builder design:
///
/// * sing-box `inbounds[]: {type: mixed, listen_port: p}` → concord `listeners[]`
///   (`type: mixed`, `listen: 127.0.0.1`, `port: p`, `proxy: sel-<bucket>`); concord
///   routes a listener by its own `proxy:`/`rule:`, so no `IN-NAME` rules are needed.
/// * sing-box `outbounds[]: {type: selector, tag: sel-x}` → `proxy-groups[]`
///   (`type: select`, `proxies: [<node ids…>, DIRECT]`). The first entry is what the
///   group starts on, so `initialSelections` reorders the group for that bucket.
/// * sing-box `experimental.clash_api` → `external-controller` + `secret`, which keeps
///   the existing Clash driver (HTTP `/proxies`, `/proxies/{name}/delay`,
///   `PUT /proxies/{group}`) working unchanged. Note that a concord built for
///   embedding ignores these two keys and needs them as `config.apply`'s
///   `source.whole.host` instead — see `embedded_concord.dart`.
///
/// Never emits `tun:` so PureLive never collides with Android `VpnService`.
abstract final class ConcordProfileBuilder {
  /// DNS servers used for direct and proxied lookups alike.
  static const List<String> nameServers = ['223.5.5.5', '1.1.1.1'];

  /// Builds the complete Clash profile text for [nodes] and per-bucket loopback ports
  /// [bucketPorts]. [controllerPort]/[secret] back the Clash REST API used by the app.
  static String buildLoopbackProfile({
    required List<ProxyNode> nodes,
    required Map<SiteRoutingBucket, int> bucketPorts,
    required int controllerPort,
    required String secret,
    int? probePort,
    Map<SiteRoutingBucket, String> initialSelections = const {},
  }) {
    final proxies = <Map<String, Object?>>[];
    final nodeIds = <String>{};
    for (final node in nodes) {
      final converted = convertNode(node);
      if (converted != null && nodeIds.add(node.id)) proxies.add(converted);
    }

    final groups = <Map<String, Object?>>[];
    final listeners = <Map<String, Object?>>[];
    void addSelector(String name, int port, String? preferred) {
      final order = <String>[
        if (preferred != null && nodeIds.contains(preferred)) preferred,
        ...nodeIds.where((id) => id != preferred),
        'DIRECT',
      ];
      groups.add({'name': 'sel-$name', 'type': 'select', 'proxies': order});
      listeners.add({
        'name': 'in-$name',
        'type': 'mixed',
        'port': port,
        'listen': '127.0.0.1',
        'proxy': 'sel-$name',
        'udp': true,
      });
    }

    for (final entry in bucketPorts.entries) {
      if (entry.key == SiteRoutingBucket.domesticDirect) continue;
      addSelector(entry.key.name, entry.value, initialSelections[entry.key]);
    }
    if (probePort != null) addSelector('probe', probePort, null);

    final profile = <String, Object?>{
      'mode': 'rule',
      'log-level': 'warning',
      'ipv6': false,
      'external-controller': '127.0.0.1:$controllerPort',
      'secret': secret,
      'dns': <String, Object?>{
        'enable': true,
        'ipv6': false,
        'enhanced-mode': 'normal',
        'nameserver': nameServers,
      },
      'proxies': proxies,
      'proxy-groups': groups,
      'listeners': listeners,
      'rules': const <String>['MATCH,DIRECT'],
    };
    return _emitDocument(profile);
  }

  /// Converts one canonical [ProxyNode] into a Clash `proxies:` entry, or `null` when a
  /// required credential is missing (the node is then skipped, as sing-box's builder did).
  static Map<String, Object?>? convertNode(ProxyNode node) {
    final id = node.id;
    if (id.isEmpty || node.server.isEmpty || node.port <= 0) return null;
    final tls = <String, Object?>{
      if (node.sni != null && node.sni!.isNotEmpty) 'servername': node.sni,
      if (node.allowInsecure) 'skip-cert-verify': true,
      if (node.alpn.isNotEmpty) 'alpn': node.alpn,
      if (node.fingerprint != null && node.fingerprint!.isNotEmpty)
        'client-fingerprint': node.fingerprint,
    };
    final transport = _transport(node);

    switch (node.protocol) {
      case ProxyProtocol.vless:
        final uuid = node.credentials['uuid']?.trim() ?? '';
        if (uuid.isEmpty) return null;
        return {
          'name': id,
          'type': 'vless',
          'server': node.server,
          'port': node.port,
          'uuid': uuid,
          'udp': true,
          if (node.tls) 'tls': true,
          ...tls,
          if (node.flow != null && node.flow!.isNotEmpty) 'flow': node.flow,
          if (node.realityPublicKey != null &&
              node.realityPublicKey!.isNotEmpty)
            'reality-opts': {
              'public-key': node.realityPublicKey,
              if (node.realityShortId != null &&
                  node.realityShortId!.isNotEmpty)
                'short-id': node.realityShortId,
            },
          ...?transport,
        };
      case ProxyProtocol.vmess:
        final uuid = node.credentials['uuid']?.trim() ?? '';
        if (uuid.isEmpty) return null;
        return {
          'name': id,
          'type': 'vmess',
          'server': node.server,
          'port': node.port,
          'uuid': uuid,
          'alterId':
              int.tryParse(node.credentials['alterId']?.trim() ?? '') ?? 0,
          'cipher': node.cipher ?? 'auto',
          'udp': true,
          if (node.tls) 'tls': true,
          ...tls,
          ...?transport,
        };
      case ProxyProtocol.trojan:
        final password = node.credentials['password'] ?? '';
        if (password.isEmpty) return null;
        return {
          'name': id,
          'type': 'trojan',
          'server': node.server,
          'port': node.port,
          'password': password,
          'udp': true,
          ...tls,
          ...?transport,
        };
      case ProxyProtocol.shadowsocks:
        final cipher = node.cipher ?? node.credentials['method']?.trim() ?? '';
        final password = node.credentials['password'] ?? '';
        if (cipher.isEmpty || password.isEmpty) return null;
        return {
          'name': id,
          'type': 'ss',
          'server': node.server,
          'port': node.port,
          'cipher': cipher,
          'password': password,
          'udp': true,
        };
      case ProxyProtocol.hysteria2:
        final password =
            node.credentials['password'] ?? node.credentials['auth'] ?? '';
        if (password.isEmpty) return null;
        return {
          'name': id,
          'type': 'hysteria2',
          'server': node.server,
          'port': node.port,
          'password': password,
          'udp': true,
          if (node.sni != null && node.sni!.isNotEmpty) 'sni': node.sni,
          if (node.allowInsecure) 'skip-cert-verify': true,
          if (node.alpn.isNotEmpty) 'alpn': node.alpn,
        };
      case ProxyProtocol.tuic:
        final uuid = node.credentials['uuid']?.trim() ?? '';
        final password = node.credentials['password'] ?? '';
        if (uuid.isEmpty) return null;
        return {
          'name': id,
          'type': 'tuic',
          'server': node.server,
          'port': node.port,
          'uuid': uuid,
          'password': password,
          'udp': true,
          if (node.sni != null && node.sni!.isNotEmpty) 'sni': node.sni,
          if (node.allowInsecure) 'skip-cert-verify': true,
          if (node.alpn.isNotEmpty) 'alpn': node.alpn,
        };
      case ProxyProtocol.wireguard:
        final privateKey = node.credentials['privateKey']?.trim() ?? '';
        final publicKey = node.credentials['publicKey']?.trim() ?? '';
        if (privateKey.isEmpty || publicKey.isEmpty) return null;
        return {
          'name': id,
          'type': 'wireguard',
          'server': node.server,
          'port': node.port,
          'ip': node.credentials['address']?.trim() ?? '10.0.0.2/32',
          'private-key': privateKey,
          'public-key': publicKey,
          'udp': true,
        };
      case ProxyProtocol.http:
        return {
          'name': id,
          'type': 'http',
          'server': node.server,
          'port': node.port,
          if (node.tls) 'tls': true,
          if (node.allowInsecure) 'skip-cert-verify': true,
          if (node.credentials['username'] != null)
            'username': node.credentials['username'],
          if (node.credentials['password'] != null)
            'password': node.credentials['password'],
        };
      case ProxyProtocol.socks5:
        return {
          'name': id,
          'type': 'socks5',
          'server': node.server,
          'port': node.port,
          'udp': true,
          if (node.credentials['username'] != null)
            'username': node.credentials['username'],
          if (node.credentials['password'] != null)
            'password': node.credentials['password'],
        };
    }
  }

  static Map<String, Object?>? _transport(ProxyNode node) =>
      switch (node.network) {
        'ws' => {
          'network': 'ws',
          if (node.path != null && node.path!.isNotEmpty)
            'ws-opts': {
              'path': node.path,
              if (node.hostHeader != null && node.hostHeader!.isNotEmpty)
                'headers': {'Host': node.hostHeader},
            },
        },
        'grpc' => {
          'network': 'grpc',
          if (node.path != null && node.path!.isNotEmpty)
            'grpc-opts': {'grpc-service-name': node.path},
        },
        'httpupgrade' => {
          'network': 'httpupgrade',
          'ws-opts': {
            if (node.path != null && node.path!.isNotEmpty) 'path': node.path,
            if (node.hostHeader != null && node.hostHeader!.isNotEmpty)
              'headers': {'Host': node.hostHeader},
          },
        },
        _ => null,
      };

  // --- minimal deterministic YAML emitter (block style, single-quoted strings) ---

  static String _emitDocument(Map<String, Object?> profile) {
    final buffer = StringBuffer()
      ..writeln(
        '# PureLive 内嵌 concord 配置（仅 loopback，无 TUN）；由 ConcordProfileBuilder 生成，请勿手改。',
      );
    _emitMap(buffer, profile, 0);
    return buffer.toString();
  }

  static void _emitMap(
    StringBuffer out,
    Map<Object?, Object?> map,
    int indent,
  ) {
    final pad = ' ' * indent;
    for (final entry in map.entries) {
      final key = _scalar(entry.key);
      final value = entry.value;
      if (value is Map<Object?, Object?> && value.isNotEmpty) {
        out.writeln('$pad$key:');
        _emitMap(out, value, indent + 2);
      } else if (value is List && value.isNotEmpty && value.first is Map) {
        out.writeln('$pad$key:');
        for (final item in value) {
          _emitListItem(out, item as Map<Object?, Object?>, indent + 2);
        }
      } else if (value is List && value.isNotEmpty) {
        out.writeln('$pad$key:');
        for (final item in value) {
          out.writeln('$pad  - ${_scalar(item)}');
        }
      } else if (value is Map || value is List) {
        out.writeln('$pad$key: ${value is Map ? '{}' : '[]'}');
      } else {
        out.writeln('$pad$key: ${_scalar(value)}');
      }
    }
  }

  static void _emitListItem(
    StringBuffer out,
    Map<Object?, Object?> item,
    int indent,
  ) {
    final pad = ' ' * indent;
    var first = true;
    for (final entry in item.entries) {
      final key = _scalar(entry.key);
      final value = entry.value;
      final lead = first ? '$pad- ' : '$pad  ';
      first = false;
      if (value is Map<Object?, Object?> && value.isNotEmpty) {
        out.writeln('$lead$key:');
        _emitMap(out, value, indent + 4);
      } else if (value is List && value.isNotEmpty) {
        out.writeln('$lead$key:');
        for (final element in value) {
          if (element is Map<Object?, Object?>) {
            out.writeln('$pad    -');
            _emitMap(out, element, indent + 6);
          } else {
            out.writeln('$pad    - ${_scalar(element)}');
          }
        }
      } else if (value is List) {
        out.writeln('$lead$key: []');
      } else {
        out.writeln('$lead$key: ${_scalar(value)}');
      }
    }
  }

  static String _scalar(Object? value) => switch (value) {
    null => 'null',
    final bool v => v ? 'true' : 'false',
    final num v => v.toString(),
    _ => "'${value.toString().replaceAll("'", "''")}'",
  };
}
