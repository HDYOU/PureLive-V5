// RoyalCams' public chat (the BongaCams white-label chat service): the amf
// bootstrap, the join frames, pushed chat / tip / notice frames, and the
// connect flow over a fake socket and a fake HTTP.
import 'dart:async';
import 'dart:convert';

import 'package:live_core/live_core.dart' as lc;
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_net/live_net.dart';
import 'package:test/test.dart';

const _slug = 'xiaoxiao2005';

const lc.RoyalDanmakuArgs _args = lc.RoyalDanmakuArgs(slug: _slug);

/// A successful `getRoomData` answer.
String _roomData({
  String dataKey = '044646a95198a1f9e8380c2a22fc1470',
  String username = 'guest991259388',
  String displayName = 'Guest991259388',
  String room = _slug,
}) => jsonEncode({
  'status': 'success',
  'userData': {
    'username': username,
    'displayName': displayName,
    'location': 'China',
    'chathost': room,
    'isRu': false,
    'nc': true,
    'ts': 1797257706,
  },
  'localData': {'dataKey': dataKey, 'vsid': '65', 'videoServerUrl': r'\/\/live-edge65-rn.bcvcdn.com'},
  'performerData': {'username': room, 'showType': 'public', 'isOnline': true},
});

/// One pushed chat line.
String _chatPush({
  String id = '50',
  String message = 'Thank you! You&#39;re the best ! ❤️',
  String username = 'viewer01',
  String displayName = 'Viewer One',
  String role = 'member',
  Object? accessLevel = 7,
  int ts = 1797257800000,
}) => jsonEncode({
  'type': 'ServerMessageEvent:CHAT_INCOMING_MESSAGE',
  'body': {
    'id': id,
    'type': 'public-chat',
    'message': message,
    'author': {
      'chathost': _slug,
      'username': username,
      'displayName': displayName,
      'avatarUrl': '/0da/a.jpg',
      'showType': 'public',
      'role': role,
      'accessLevel': ?accessLevel,
      'isPerformer': role == 'model',
    },
  },
  'ts': ts,
});

/// One pushed tip.
String _tipPush({int amount = 38, String username = 'patron', String displayName = 'Patron', int ts = 1797257810000}) =>
    jsonEncode({
      'type': 'ServerMessageEvent:INCOMING_TIP',
      'body': {
        'a': amount,
        'st': '',
        'sx': <String, Object?>{},
        'f': {
          'chathost': _slug,
          'username': username,
          'displayName': displayName,
          'avatarUrl': '/0da/b.jpg',
          'role': 'member',
          'accessLevel': 3,
          'isLogged': true,
        },
      },
      'ts': ts,
    });

/// One pushed notice; [message] is what the site puts in `body.message`.
String _noticePush({String message = 'Welcome to the room, be nice!', String user = _slug, int ts = 1797257820000}) =>
    jsonEncode({
      'type': 'ServerMessageEvent:INCOMING_NOTICE',
      'body': {
        'message': message,
        'type': 'notice',
        'style': <String, Object?>{},
        'u': user,
        'r': _slug,
        'lang': 'enc:',
        'cyr': false,
      },
      'ts': ts,
    });

final class _Http implements LiveHttp {
  new(this.script);

  /// Each entry is a response body, a [LiveResponse], or an exception to
  /// throw; the last entry repeats.
  final List<Object> script;
  final List<LiveRequest> requests = [];

  @override
  Future<LiveResponse> send(LiveRequest request) async {
    requests.add(request);
    final answer = script[requests.length - 1 < script.length ? requests.length - 1 : script.length - 1];
    if (answer is Exception) throw answer;
    if (answer is LiveResponse) return answer;
    return LiveResponse(status: 200, bytes: utf8.encode(answer as String), url: request.url);
  }

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) => throw UnimplementedError();

  @override
  void close() {}
}

final class _Channel implements SocketChannel {
  final StreamController<Object?> incoming = StreamController<Object?>();
  final List<Object> sent = [];
  bool closed = false;

  @override
  Stream<Object?> get stream => incoming.stream;

  @override
  void add(Object data) {
    if (closed) throw StateError('socket is closed');
    sent.add(data);
  }

  @override
  Future<void> close([int? code, String? reason]) async => closed = true;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  Future<void> receive(Object frame) async {
    incoming.add(frame);
    await Future<void>.delayed(Duration.zero);
  }
}

final class _Connector {
  new();

  final List<Uri> endpoints = [];
  final List<Map<String, String>> headers = [];
  final List<_Channel> channels = [];

  Future<SocketChannel> call(
    Uri endpoint, {
    required Map<String, String> headers,
    required Iterable<String>? protocols,
    required ProxyRoute route,
    required Duration connectTimeout,
  }) async {
    endpoints.add(endpoint);
    this.headers.add(headers);
    final channel = _Channel();
    channels.add(channel);
    return channel;
  }
}

List<DanmakuEvent> _record(DanmakuConnection connection) {
  final events = <DanmakuEvent>[];
  connection.events.listen(events.add);
  return events;
}

List<lc.LiveMessage> _messages(List<DanmakuEvent> events) => [
  for (final event in events)
    if (event is DanmakuReceived) event.message,
];

Future<void> _until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not reached');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  group('protocol', () {
    test('the room data request repeats args[] (a map would collapse them)', () {
      final body = RoyalDanmakuProtocol.roomDataBody(_slug);
      expect(body, 'method=getRoomData&args[]=$_slug&args[]=1&args[]=');
      expect(
        RoyalDanmakuProtocol.roomDataUrl(DateTime.fromMillisecondsSinceEpoch(1797257800000)).toString(),
        'https://cn.royalcams.com/tools/amf.php?t=1797257800000',
      );
      expect(RoyalDanmakuProtocol.roomDataHeaders(_slug), {
        'user-agent': lc.RoyalApi.userAgent,
        'x-requested-with': 'XMLHttpRequest',
        'referer': 'https://cn.royalcams.com/$_slug',
        'content-type': 'application/x-www-form-urlencoded; charset=utf-8',
      });
    });

    test('the session keeps the backend guest verbatim', () {
      final session = RoyalDanmakuProtocol.session(jsonDecode(_roomData()))!;
      expect(session.dataKey, '044646a95198a1f9e8380c2a22fc1470');
      expect(session.room, _slug);
      expect(session.guest['username'], 'guest991259388');
      expect(session.guest['chathost'], _slug);
      expect(RoyalDanmakuProtocol.session(jsonDecode('{"status":"error"}')), isNull);
      expect(RoyalDanmakuProtocol.session(jsonDecode('{"status":"success","localData":{},"userData":{}}')), isNull);
    });

    test("the guest is the web client's userData, without the mobile flags", () {
      final answer = jsonDecode(_roomData()) as Map<String, Object?>;
      final guest = RoyalDanmakuProtocol.guest(answer['userData']! as Map<String, Object?>);
      expect(guest.keys, [
        'username',
        'displayName',
        'location',
        'chathost',
        'isRu',
        'nc',
        'ts',
        'isPerformer',
        'hasStream',
        'isLogged',
        'isPayable',
        'showType',
      ]);
      // A guest with no page behind it must not claim the mobile layout: the
      // backend then never answers the join (checked against the live site).
      expect(guest.containsKey('isMobile'), isFalse);
      expect(guest['showType'], 'public');
      expect(guest['isLogged'], isFalse);
      // A guest the answer leaves short still gets a place and a time.
      final sparse = RoyalDanmakuProtocol.guest(const {'username': 'guest1', 'displayName': 'Guest1'});
      expect(sparse['location'], 'China');
      expect(sparse['ts'], isA<int>());
    });

    test('join frames and the keep-alive', () {
      final session = RoyalDanmakuProtocol.session(jsonDecode(_roomData()))!;
      expect(jsonDecode(RoyalDanmakuProtocol.joinRoom(1, _slug, session)), {
        'id': 1,
        'name': 'joinRoom',
        'args': [_slug, session.guest, session.dataKey],
      });
      expect(jsonDecode(RoyalDanmakuProtocol.connect(2)), {
        'id': 2,
        'name': 'ChatModule.connect',
        'args': ['public-chat'],
      });
      expect(jsonDecode(RoyalDanmakuProtocol.heartbeat(5)), {'id': 5, 'name': 'ping', 'args': <Object>[]});
    });

    test('a chat line: sender, text unescaped, id, time', () {
      final frame = RoyalDanmakuProtocol.decode(_chatPush());
      final msg = frame.messages.single;
      expect(msg.type, lc.LiveMessageType.chat);
      expect(msg.userName, 'Viewer One');
      expect(msg.userId, 'viewer01');
      expect(msg.message, "Thank you! You're the best ! ❤️");
      expect(msg.messageId, '50');
      expect(msg.sentAt, DateTime.fromMillisecondsSinceEpoch(1797257800000));
      expect(msg.userLevel, '7');
      expect(msg.userLevelValue, 7);
    });

    test("the model's own lines are marked, and private rooms are not read", () {
      final model = RoyalDanmakuProtocol.decode(_chatPush(role: 'model')).messages.single;
      // The model is marked in the fan-badge slot; the level slot stays a
      // number, or the panel writes "Lv.主播".
      expect(model.fansName, '主播本人');
      // The level slot stays a number even for the model: a word there reads
      // "Lv.主播", since the panel writes the "Lv." itself.
      expect(model.userLevel, '7');
      expect(model.userLevelValue, 7);
      expect(RoyalDanmakuProtocol.decode(_chatPush(message: '   ')).messages, isEmpty);
      final private = RoyalDanmakuProtocol.decode(
        jsonEncode({
          'type': 'ServerMessageEvent:CHAT_INCOMING_MESSAGE',
          'body': {
            'id': '9',
            'type': 'private-chat',
            'message': 'hi',
            'author': {'username': 'x'},
          },
        }),
      );
      expect(private.messages, isEmpty);
    });

    test("the site's emoticon codes become pictures of its CDN", () {
      final emotes = RoyalDanmakuProtocol.emotes(':big01 :big_130 :big_01 :zzz_unknown');
      expect(emotes.map((emote) => emote.code), [':big01', ':big_130']);
      expect(emotes.first.url, 'https://i.bgicdn.com/images/chat/smiles/big/f6caa6b0.gif');
      expect(emotes.last.url, 'https://i.bgicdn.com/images/chat/smiles/big/20150122_49.gif');
      // A code is read on a word boundary, the way the web client reads it.
      expect(RoyalDanmakuProtocol.emotes('12:05'), isEmpty);
      expect(RoyalDanmakuProtocol.emotes(':big01x'), isEmpty);
      expect(RoyalDanmakuProtocol.emotes(':big01:big01').map((emote) => emote.code), [':big01']);
      // The small set (":hi", ":wow", ":smile") is a picture on the CDN too,
      // the static one: its animated source is twice the bytes.
      // The small set (":hi", ":wow", ":smile") is an animation, not a still:
      // the site's chat plays it.
      expect(RoyalDanmakuProtocol.emotes(':hi :wow').map((emote) => emote.url), [
        'https://i.bgicdn.com/images/chat/smiles/v3/hi.gif',
        'https://i.bgicdn.com/images/chat/smiles/v3/wow.gif',
      ]);
    });

    test('a chat line carries its emoticons', () {
      final frame = RoyalDanmakuProtocol.decode(_chatPush(message: 'hello :big32 :sad'));
      final line = frame.messages.single;
      expect(line.message, 'hello :big32 :sad');
      expect(line.emotes.map((emote) => emote.code), [':big32', ':sad']);
      expect(line.emotes.first.url, 'https://i.bgicdn.com/images/chat/smiles/big/24f8835d.gif');
      // A line without codes carries none.
      expect(RoyalDanmakuProtocol.decode(_chatPush(message: 'hello')).messages.single.emotes, isEmpty);
    });

    test('a tip is a gift of tokens, written in yuan', () {
      final msg = RoyalDanmakuProtocol.decode(_tipPush()).messages.single;
      expect(msg.type, lc.LiveMessageType.gift);
      expect(msg.userName, 'Patron');
      expect(msg.userId, 'patron');
      expect(msg.message, '代币 ×38');
      final gift = msg.data! as lc.LiveGift;
      expect(gift.kind, lc.LiveGiftKind.tip);
      expect(gift.count, 38);
      expect(gift.totalValue, 38);
      // The line writes yuan for the tokens, the way the family's other site
      // counts them.
      expect(gift.unit, lc.LiveGiftUnit.yuan);
      // 38 yuan is ranked now that the amount has a unit.
      expect(gift.tier, lc.LiveGiftTier.valuable);
      // A tip of nothing is not a line.
      expect(RoyalDanmakuProtocol.decode(_tipPush(amount: 0)).messages, isEmpty);
    });

    test('a goal update is the goal and its progress in yuan', () {
      final goal = RoyalDanmakuProtocol.decode(
        jsonEncode({
          'type': 'ServerMessageEvent:COUNTDOWN_GOAL_UPDATE',
          'body': {
            'currentGoal': {
              'id': 'g',
              'total': 51700,
              'remain': 47493,
              'raised': 4207,
              'description': 'gift for Alice',
              'isActive': true,
            },
            'completedGoals': [
              {'id': 'done', 'total': 3000, 'raised': 3000, 'description': 'squirt'},
            ],
          },
          'ts': 1797274800420,
        }),
      ).messages;
      expect(
        [for (final message in goal) message.message],
        ['目标「squirt」已达成，共 3000 元', '代币目标「gift for Alice」 4207 / 51700 元，还差 47493 元'],
      );
      expect(goal.first.type, lc.LiveMessageType.notice);
      expect(goal.first.data, lc.LiveNoticeKind.system);
    });

    test('the hour chart announcement is a line', () {
      final winner = RoyalDanmakuProtocol.decode(
        jsonEncode({
          'type': 'ServerMessageEvent:MODEL_OF_HOUR_WINNER',
          'body': {'type': 'top_rooms', 'place': 2, 'viewersCount': 722},
          'ts': 1797274885326,
        }),
      ).messages.single;
      expect(winner.type, lc.LiveMessageType.notice);
      expect(winner.message, '本小时榜第 2 名，722 人正在看');
    });

    test('a notice is a line, and a machine notice keeps the line the web shows', () {
      final notice = RoyalDanmakuProtocol.decode(_noticePush()).messages.single;
      expect(notice.type, lc.LiveMessageType.notice);
      expect(notice.message, 'Welcome to the room, be nice!');
      // The toy bot's markup is stripped the way the web strips it.
      final toy = RoyalDanmakuProtocol.decode(
        _noticePush(message: '{"t":"cb:lovense","m":"#LN#--------[2 to 10 tokens] LUSH = 2 SEC"}'),
      ).messages.single;
      expect(toy.type, lc.LiveMessageType.notice);
      expect(toy.message, '[2 to 10 tokens] LUSH = 2 SEC');
      // A notice that only announces a person is not a line, nor is one with
      // no line of its own.
      expect(RoyalDanmakuProtocol.decode(_noticePush(message: '{"t":"cb:activity","m":""}')).messages, isEmpty);
      expect(RoyalDanmakuProtocol.decode(_noticePush(message: '{"t":"cb:lovense"}')).messages, isEmpty);
    });

    test('the join reply and the history, and junk frames', () {
      final joined = RoyalDanmakuProtocol.decode(
        jsonEncode({
          'id': 1,
          'result': {'status': 'public', 'clientId': 'c-1', 'trackList': <Object>[], 'topic': 'hello'},
        }),
      );
      expect(joined.joined, isTrue);
      expect(joined.messages, isEmpty);
      final history = RoyalDanmakuProtocol.decode(
        jsonEncode({
          'id': 2,
          'result': {
            'type': 'public-chat',
            'history': [
              (jsonDecode(_chatPush(id: '48', message: 'first')) as Map)['body'],
              (jsonDecode(_chatPush(id: '49', message: 'second')) as Map)['body'],
            ],
          },
        }),
      );
      expect(history.joined, isFalse);
      expect([for (final message in history.messages) message.message], ['first', 'second']);
      for (final junk in ['', 'nope', '[]', '{"type":"ServerMessageEvent:COUNTDOWN_GOAL_UPDATE"}']) {
        expect(RoyalDanmakuProtocol.decode(junk).isEmpty, isTrue, reason: junk);
      }
    });
  });

  group('emoticons of the users', () {
    test('a code the built-in table lacks is asked for by name, and the line carries the picture', () {
      const picture = '/smiley/07/55/neznost.gif';
      const text = 'oh :neznost and :hi and 12:05';
      final frame = RoyalDanmakuProtocol.decode(_chatPush(message: text));
      // `:hi` is the site's own table; `12:05` is a clock, not a `:0`.
      expect(frame.codes, {':neznost'});
      expect(frame.messages.single.emotes.map((emote) => emote.code), [':hi']);

      // The search matches on a prefix: `:neznost11` answers `:neznost` too.
      final answer = jsonEncode([
        {'sh': ':neznost11', 'ur': '/smiley/07/55/neznost11.gif'},
        {'sh': ':neznost', 'ur': picture},
      ]);
      expect(RoyalDanmakuProtocol.emotePicture(':neznost', answer), 'https://i.bgicdn.com$picture');
      expect(RoyalDanmakuProtocol.emotePicture(':neznost', '[]'), isNull);
      expect(RoyalDanmakuProtocol.emoteUrl(':neznost').queryParameters, {'q': 'neznost', 'onlyGraphics': '1'});

      final read = RoyalDanmakuProtocol.decode(
        _chatPush(message: text),
        resolved: {':neznost': 'https://i.bgicdn.com$picture'},
      );
      expect(read.codes, isEmpty);
      expect(
        [for (final emote in read.messages.single.emotes) '${emote.code} ${emote.url}'],
        [':hi https://i.bgicdn.com/images/chat/smiles/v3/hi.gif', ':neznost https://i.bgicdn.com$picture'],
      );
      // Read once more, the line keeps the picture even though the answer is old.
      expect(read.messages.single.message, text);
    });
  });

  group('connection', () {
    test('timing: keep-alive 30 s, join timeout 12 s', () {
      final connection = RoyalDanmakuConnection(http: _Http([_roomData()]));
      expect(connection.site, 'royal');
      expect(connection.policy.heartbeatInterval, const Duration(seconds: 30));
      expect(connection.policy.joinTimeout, const Duration(seconds: 12));
      expect(RoyalDanmakuProtocol.endpoints, hasLength(5));
      expect(RoyalDanmakuProtocol.endpoints.first.toString(), 'wss://chat03.bcccdn.com/websocket');
    });

    test('asks amf, joins, subscribes on the reply and reads pushes', () async {
      final http = _Http([_roomData()]);
      final connector = _Connector();
      final connection = RoyalDanmakuConnection(http: http, connector: connector.call);
      final events = _record(connection);
      await connection.connect(_args);

      final request = http.requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '/tools/amf.php');
      expect(utf8.decode(request.body!), RoyalDanmakuProtocol.roomDataBody(_slug));
      expect(request.headers['referer'], 'https://cn.royalcams.com/$_slug');

      expect(connector.headers.single, RoyalDanmakuProtocol.handshakeHeaders);
      final channel = connector.channels.single;
      final join = jsonDecode(channel.sent.single as String) as Map<String, Object?>;
      expect(join['name'], 'joinRoom');
      expect(join['args'], [
        _slug,
        {
          'username': 'guest991259388',
          'displayName': 'Guest991259388',
          'location': 'China',
          'chathost': _slug,
          'isRu': false,
          'nc': true,
          'ts': 1797257706,
          'isPerformer': false,
          'hasStream': false,
          'isLogged': false,
          'isPayable': false,
          'showType': 'public',
        },
        '044646a95198a1f9e8380c2a22fc1470',
      ]);
      expect(connection.isConnected, isFalse, reason: 'the open socket is not a joined room');

      await channel.receive(
        jsonEncode({
          'id': 1,
          'result': {'status': 'public', 'clientId': 'c-1', 'trackList': <Object>[]},
        }),
      );
      expect(events.whereType<DanmakuReady>(), hasLength(1));
      expect(
        channel.sent.map((frame) => jsonDecode(frame as String)),
        containsAllInOrder([
          {
            'id': 2,
            'name': 'ChatModule.connect',
            'args': ['public-chat'],
          },
          // The viewer count comes from the user list, not from a push.
          {
            'id': 3,
            'name': 'ChatModule.syncUserList',
            'args': ['public-chat'],
          },
        ]),
      );
      // The user list answer is the room's viewers: members plus guests.
      await channel.receive(
        jsonEncode({
          'id': 3,
          'result': {'totalUsers': 20, 'totalGuests': 61, 'userListLimit': -1},
          'error': null,
        }),
      );
      final audience = _messages(events).last;
      expect(audience.type, lc.LiveMessageType.online);
      expect(audience.data, isA<lc.LiveAudienceUpdate>());
      final update = audience.data! as lc.LiveAudienceUpdate;
      expect(update.kind, lc.LiveAudienceMetricKind.onlineViewers);
      expect(update.value, 81);

      await channel.receive(
        jsonEncode({
          'id': 2,
          'result': {
            'type': 'public-chat',
            'history': [(jsonDecode(_chatPush(id: '48', message: 'earlier')) as Map)['body']],
          },
        }),
      );
      await channel.receive(_chatPush(id: '51', message: 'now'));
      await channel.receive(_tipPush());
      expect(
        [
          for (final message in _messages(events))
            if (message.type != lc.LiveMessageType.online) message.message,
        ],
        ['earlier', 'now', '代币 ×38'],
      );

      channel.sent.clear();
      connection.heartbeat();
      // The keep-alive also refreshes the count: the server pushes none.
      expect(channel.sent.map((frame) => jsonDecode(frame as String)), [
        {'id': 4, 'name': 'ping', 'args': <Object>[]},
        {
          'id': 5,
          'name': 'ChatModule.syncUserList',
          'args': ['public-chat'],
        },
      ]);
      await connection.close();
    });

    test("the join takes the backend's own name for the room, whatever case was typed", () async {
      // The backend answers `chathost` in its own capitalisation and answers
      // `joinRoom` for no other: asking in another case is met with silence,
      // so the room the user opened is joined under its canonical name.
      final http = _Http([_roomData(room: 'Na-izi')]);
      final connector = _Connector();
      final connection = RoyalDanmakuConnection(http: http, connector: connector.call);
      await connection.connect(const lc.RoyalDanmakuArgs(slug: 'na-izi'));
      final join = jsonDecode(connector.channels.single.sent.single as String) as Map<String, Object?>;
      expect(join['args'], [isA<String>(), isA<Map<String, Object?>>(), isA<String>()]);
      expect((join['args']! as List<Object?>).first, 'Na-izi');
      // The bootstrap still asks for the room as it was given.
      expect(http.requests.single.url.path, '/tools/amf.php');
    });

    test('a picture of a line is fetched before the line is shown', () async {
      final http = _Http([
        _roomData(),
        jsonEncode([
          {'sh': ':neznost', 'ur': '/smiley/07/55/neznost.gif'},
        ]),
      ]);
      final connector = _Connector();
      final connection = RoyalDanmakuConnection(http: http, connector: connector.call);
      final events = _record(connection);
      await connection.connect(_args);
      final channel = connector.channels.single;
      await channel.receive(
        jsonEncode({
          'id': 1,
          'result': {'status': 'public', 'clientId': 'c-1', 'trackList': <Object>[]},
        }),
      );
      await channel.receive(_chatPush(message: 'look :neznost'));
      await _until(() => _messages(events).any((message) => message.message.contains('neznost')));
      final line = _messages(events).last;
      expect(line.message, 'look :neznost');
      expect(
        [for (final emote in line.emotes) '${emote.code} ${emote.url}'],
        [':neznost https://i.bgicdn.com/smiley/07/55/neznost.gif'],
      );
      final ask = http.requests.last;
      expect(ask.method, 'GET');
      expect(ask.url.path, '/smile-autocompleter');
      expect(ask.url.queryParameters['q'], 'neznost');
      // Asked once, not again on the next line.
      final asked = http.requests.length;
      await channel.receive(_chatPush(id: '52', message: 'again :neznost'));
      await _until(() => _messages(events).where((message) => message.message.contains('neznost')).length == 2);
      expect(http.requests, hasLength(asked));
      expect(_messages(events).last.emotes.single.url, endsWith('/smiley/07/55/neznost.gif'));
      await connection.close();
    });

    test('a key refused three times ends without a socket', () async {
      final http = _Http([
        LiveResponse(status: 500, bytes: const [], url: RoyalDanmakuProtocol.roomDataUrl(DateTime.now())),
      ]);
      final connector = _Connector();
      final connection = RoyalDanmakuConnection(http: http, connector: connector.call);
      final events = _record(connection);
      await connection.connect(_args);
      await _until(() => events.whereType<DanmakuClosed>().isNotEmpty);
      expect(http.requests, hasLength(RoyalDanmakuConnection.roomDataAttempts));
      expect(connector.endpoints, isEmpty);
      final closed = events.whereType<DanmakuClosed>().single;
      expect(closed.reason, DanmakuCloseReason.credentialsUnavailable);
      expect(closed.detail, contains('500'));
    });

    test('an empty slug never asks', () async {
      final http = _Http([_roomData()]);
      final connection = RoyalDanmakuConnection(http: http);
      final events = _record(connection);
      await connection.connect(const lc.RoyalDanmakuArgs(slug: '  '));
      await _until(() => events.whereType<DanmakuClosed>().isNotEmpty);
      expect(http.requests, isEmpty);
      expect(events.whereType<DanmakuClosed>().single.reason, DanmakuCloseReason.connectionFailed);
    });
  });
}
