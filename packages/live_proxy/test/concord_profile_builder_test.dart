import 'package:live_proxy/live_proxy.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

ProxyNode _node({
  String id = 'node1',
  String name = 'Label 1',
  ProxyProtocol protocol = ProxyProtocol.vless,
  String server = 'px.example.com',
  int port = 443,
  bool tls = true,
  String? sni,
  String network = 'tcp',
  String? path,
  String? hostHeader,
  String? cipher,
  String? flow,
  String? realityPublicKey,
  String? realityShortId,
  Map<String, String> credentials = const {'uuid': '11111111-2222-3333-4444-555555555555'},
}) => ProxyNode(
  id: id,
  name: name,
  protocol: protocol,
  server: server,
  port: port,
  tls: tls,
  sni: sni,
  network: network,
  path: path,
  hostHeader: hostHeader,
  cipher: cipher,
  flow: flow,
  realityPublicKey: realityPublicKey,
  realityShortId: realityShortId,
  credentials: credentials,
);

Map<String, Object?> _profile(List<ProxyNode> nodes, {Map<SiteRoutingBucket, String> selections = const {}}) {
  final raw = ConcordProfileBuilder.buildLoopbackProfile(
    nodes: nodes,
    bucketPorts: {
      SiteRoutingBucket.domesticDirect: 1001,
      SiteRoutingBucket.overseasGlobal: 1002,
      SiteRoutingBucket.overseasJapan: 1003,
    },
    controllerPort: 1009,
    secret: 'secret-token',
    probePort: 1010,
    initialSelections: selections,
  );
  return (loadYaml(raw) as Map).cast<String, Object?>();
}

Map<String, Object?> _map(Object? value) => (value! as Map).cast<String, Object?>();

List<Map<String, Object?>> _maps(Object? value) => (value! as List).map(_map).toList();

void main() {
  group('ConcordProfileBuilder profile', () {
    late Map<String, Object?> profile;

    setUp(() {
      profile = _profile([
        _node(id: 'a'),
        _node(
          id: 'b',
          protocol: ProxyProtocol.shadowsocks,
          cipher: 'aes-128-gcm',
          credentials: const {'password': 'pw'},
        ),
      ]);
    });

    test('是 loopback-only，从不带 TUN', () {
      final text = ConcordProfileBuilder.buildLoopbackProfile(
        nodes: [_node()],
        bucketPorts: {SiteRoutingBucket.overseasGlobal: 1002},
        controllerPort: 1009,
        secret: 's',
      );
      expect(text, isNot(contains('tun')));
      expect(profile.containsKey('tun'), isFalse);
    });

    test('每个非直连 bucket 一个 mixed listener，加一条独立 probe', () {
      final listeners = _maps(profile['listeners']);
      expect(listeners.map((l) => l['name']), ['in-overseasGlobal', 'in-overseasJapan', 'in-probe']);
      expect(listeners.every((l) => l['type'] == 'mixed'), isTrue);
      expect(listeners.every((l) => l['listen'] == '127.0.0.1'), isTrue);
      expect(listeners.map((l) => l['port']), [1002, 1003, 1010]);
      // domesticDirect 不建 listener：直连不经过内核。
      expect(listeners.any((l) => l['port'] == 1001), isFalse);
      expect(listeners.map((l) => l['proxy']), ['sel-overseasGlobal', 'sel-overseasJapan', 'sel-probe']);
    });

    test('selector 组以节点 id 为成员，DIRECT 兜底并排在最后', () {
      final groups = _maps(profile['proxy-groups']);
      expect(groups.map((g) => g['name']), ['sel-overseasGlobal', 'sel-overseasJapan', 'sel-probe']);
      expect(groups.every((g) => g['type'] == 'select'), isTrue);
      for (final group in groups) {
        expect(group['proxies'], ['a', 'b', 'DIRECT']);
      }
      expect(_maps(profile['proxies']).map((p) => p['name']), ['a', 'b']);
    });

    test('初始选择把该组首项提到最前，其余组不受影响', () {
      final selected = _profile(
        [_node(id: 'a'), _node(id: 'b')],
        selections: {SiteRoutingBucket.overseasJapan: 'b'},
      );
      final groups = _maps(selected['proxy-groups']);
      expect(groups[0]['proxies'], ['a', 'b', 'DIRECT']);
      expect(groups[1]['proxies'], ['b', 'a', 'DIRECT']);
      // 未知 id 不会进组。
      final unknown = _profile([_node(id: 'a')], selections: {SiteRoutingBucket.overseasGlobal: 'missing'});
      expect(_maps(unknown['proxy-groups'])[0]['proxies'], ['a', 'DIRECT']);
    });

    test('Clash REST 控制器与 secret 写进 profile', () {
      expect(profile['external-controller'], '127.0.0.1:1009');
      expect(profile['secret'], 'secret-token');
      expect(profile['mode'], 'rule');
      expect(profile['rules'], ['MATCH,DIRECT']);
    });

    test('同一输入产出逐字节相同的 profile', () {
      final nodes = [_node(id: 'a'), _node(id: 'b')];
      String build() => ConcordProfileBuilder.buildLoopbackProfile(
        nodes: nodes,
        bucketPorts: {SiteRoutingBucket.overseasGlobal: 1002},
        controllerPort: 1009,
        secret: 's',
        probePort: 1010,
        initialSelections: {SiteRoutingBucket.overseasGlobal: 'b'},
      );
      expect(build(), build());
    });

    test('产出的 profile 能被本仓库 Clash 解析器读回节点', () {
      final parsed = ClashYamlParser.parse(
        ConcordProfileBuilder.buildLoopbackProfile(
          nodes: [
            _node(id: 'a', server: 'a.example.com'),
            _node(
              id: 'b',
              protocol: ProxyProtocol.trojan,
              credentials: const {'password': 'pw'},
              server: 'b.example.com',
            ),
          ],
          bucketPorts: {SiteRoutingBucket.overseasGlobal: 1002},
          controllerPort: 1009,
          secret: 's',
        ),
      );
      expect(parsed.nodes.map((n) => n.server), containsAll(['a.example.com', 'b.example.com']));
    });

    test('缺少必需凭据的节点被跳过而不是写进坏配置', () {
      final text = ConcordProfileBuilder.buildLoopbackProfile(
        nodes: [
          _node(id: 'bad', credentials: const {}),
          _node(id: 'good'),
        ],
        bucketPorts: {SiteRoutingBucket.overseasGlobal: 1002},
        controllerPort: 1009,
        secret: 's',
      );
      final proxies = _maps((loadYaml(text) as Map<Object?, Object?>)['proxies']);
      expect(proxies.map((p) => p['name']), ['good']);
    });
  });

  group('ConcordProfileBuilder.convertNode', () {
    test('VLESS + TLS + WS + REALITY 映射成 Clash 字段', () {
      final entry = ConcordProfileBuilder.convertNode(
        _node(
          sni: 'cdn.example.com',
          network: 'ws',
          path: '/ray',
          hostHeader: 'cdn.example.com',
          flow: 'xtls-rprx-vision',
          realityPublicKey: 'PUBKEY',
          realityShortId: 'abcd',
        ),
      )!;
      expect(entry['type'], 'vless');
      expect(entry['uuid'], '11111111-2222-3333-4444-555555555555');
      expect(entry['tls'], isTrue);
      expect(entry['servername'], 'cdn.example.com');
      expect(entry['flow'], 'xtls-rprx-vision');
      expect(entry['network'], 'ws');
      expect(_map(entry['ws-opts'])['path'], '/ray');
      expect(_map(_map(entry['ws-opts'])['headers'])['Host'], 'cdn.example.com');
      expect(_map(entry['reality-opts'])['public-key'], 'PUBKEY');
      expect(_map(entry['reality-opts'])['short-id'], 'abcd');
    });

    test('VLESS 缺 uuid 返回 null', () {
      expect(ConcordProfileBuilder.convertNode(_node(credentials: const {})), isNull);
    });

    test('gRPC 传输写 grpc-opts', () {
      final entry = ConcordProfileBuilder.convertNode(_node(network: 'grpc', path: 'svc'))!;
      expect(entry['network'], 'grpc');
      expect(_map(entry['grpc-opts'])['grpc-service-name'], 'svc');
    });

    test('Shadowsocks / VMess / Trojan / Hysteria2 / TUIC / WireGuard / HTTP / SOCKS5', () {
      final ss = ConcordProfileBuilder.convertNode(
        _node(
          protocol: ProxyProtocol.shadowsocks,
          cipher: 'chacha20-ietf-poly1305',
          credentials: const {'password': 'pw'},
        ),
      )!;
      expect(ss['type'], 'ss');
      expect(ss['cipher'], 'chacha20-ietf-poly1305');

      final vmess = ConcordProfileBuilder.convertNode(
        _node(protocol: ProxyProtocol.vmess, cipher: 'auto', credentials: const {'uuid': 'u', 'alterId': '0'}),
      )!;
      expect(vmess['type'], 'vmess');
      expect(vmess['alterId'], 0);

      final trojan = ConcordProfileBuilder.convertNode(
        _node(protocol: ProxyProtocol.trojan, credentials: const {'password': 'pw'}),
      )!;
      expect(trojan['type'], 'trojan');
      expect(trojan['password'], 'pw');

      final hy2 = ConcordProfileBuilder.convertNode(
        _node(protocol: ProxyProtocol.hysteria2, credentials: const {'password': 'pw'}),
      )!;
      expect(hy2['type'], 'hysteria2');

      final tuic = ConcordProfileBuilder.convertNode(
        _node(protocol: ProxyProtocol.tuic, credentials: const {'uuid': 'u', 'password': 'pw'}),
      )!;
      expect(tuic['type'], 'tuic');
      expect(tuic['uuid'], 'u');

      final wg = ConcordProfileBuilder.convertNode(
        _node(
          protocol: ProxyProtocol.wireguard,
          credentials: const {'privateKey': 'priv', 'publicKey': 'pub', 'address': '10.0.0.2/32'},
        ),
      )!;
      expect(wg['type'], 'wireguard');
      expect(wg['private-key'], 'priv');
      expect(wg['public-key'], 'pub');

      final http = ConcordProfileBuilder.convertNode(_node(protocol: ProxyProtocol.http, tls: false))!;
      expect(http['type'], 'http');

      final socks = ConcordProfileBuilder.convertNode(_node(protocol: ProxyProtocol.socks5))!;
      expect(socks['type'], 'socks5');
    });

    test('WireGuard 缺密钥 / 端口非法时返回 null', () {
      expect(
        ConcordProfileBuilder.convertNode(_node(protocol: ProxyProtocol.wireguard, credentials: const {})),
        isNull,
      );
      expect(ConcordProfileBuilder.convertNode(_node(port: 0)), isNull);
    });
  });
}
