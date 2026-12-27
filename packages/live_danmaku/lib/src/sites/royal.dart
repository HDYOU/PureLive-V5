import 'dart:async';
import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_danmaku/src/connection.dart';
import 'package:live_danmaku/src/connection_base.dart';
import 'package:live_danmaku/src/sites/royal_emotes.dart';
import 'package:live_danmaku/src/socket_connection.dart';
import 'package:live_net/live_net.dart';
import 'package:meta/meta.dart';

/// One `getRoomData` answer of RoyalCams' `amf.php`: the guest the chat
/// backend will accept and the key it joins with.
@immutable
final class RoyalChatSession {
  /// Creates the session.
  const new({required this.room, required this.dataKey, required this.guest});

  /// The backend's own name for the room (`userData.chathost`). It is the
  /// only capitalisation the join accepts: a slug typed in another case is
  /// answered by `joinRoom` with silence, forever.
  final String room;

  /// `localData.dataKey`, the room key handed to `joinRoom`.
  final String dataKey;

  /// `userData` as the backend gave it: the guest's `username`,
  /// `displayName`, `chathost` and `ts`. It is passed back verbatim, which
  /// is what makes the join answer.
  final Map<String, Object?> guest;

  @override
  String toString() => 'RoyalChatSession($room, $dataKey)';
}

/// What one frame of RoyalCams' public chat carried.
@immutable
final class RoyalDanmakuFrame {
  /// Creates a frame.
  const new({this.messages = const [], this.joined = false, this.codes = const {}});

  /// Messages in wire order (a `ChatModule.connect` answer carries the
  /// room's history here).
  final List<LiveMessage> messages;

  /// The frame answered `joinRoom`; the chat is joined and
  /// `ChatModule.connect` follows.
  final bool joined;

  /// The emoticon codes of the lines that the site's own table does not
  /// cover (`:neznost`, `:open_dk`: pictures its users uploaded), which the
  /// site resolves by name. The connection asks for them and reads the frame
  /// again with the answers.
  final Set<String> codes;

  /// Whether the frame carried nothing at all.
  bool get isEmpty => messages.isEmpty && !joined;
}

/// RoyalCams' public chat (BongaCams' white-label chat service), without I/O.
///
/// The room page is not needed: one POST to `/tools/amf.php` answers the
/// guest and the `dataKey`, and the socket then joins with them:
///
/// 1. `POST /tools/amf.php?t=<ms>` with the body `method=getRoomData` and
///    **three** `args[]` values (`<slug>`, `1`, empty). The three are
///    positional; `1` selects the public room and an empty third argument
///    must still be sent, otherwise the answer is the site's default room
///    and the join stays silent. Neither a cookie nor the page's
///    `_csrf_token` is required.
/// 2. `wss://chatNN.bcccdn.com/websocket`, `origin` the web site: the
///    backend picks one host per page load, so several are tried.
/// 3. `{"id":1,"name":"joinRoom","args":[<slug>,<userData>,<dataKey>]}`; the
///    answer with `result.status` joins the room.
/// 4. `{"id":2,"name":"ChatModule.connect","args":["public-chat"]}`; its
///    `result.history` is the chat so far and the pushes follow.
/// 5. Pushes are `{"type":"ServerMessageEvent:<NAME>","body":…,"ts":…}`;
///    `CHAT_INCOMING_MESSAGE`, `INCOMING_TIP` and `INCOMING_NOTICE` are read.
///
/// The address of an offline room answers, but the join is never confirmed:
/// only live rooms are joined (the room detail hands the danmaku arguments
/// out for those).
abstract final class RoyalDanmakuProtocol {
  /// The site the chat belongs to: the `cn` mirror answers the same backend
  /// as the white-label domain, and it is the one that serves the chat here.
  static const String web = RoyalApi.cn;

  /// The browser the site answers.
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  /// Chat backends, in the order they are tried. `chat06` fails TLS and
  /// `chat01`, `chat02` and `chat09`+ do not resolve.
  static const List<String> hosts = ['chat03', 'chat04', 'chat05', 'chat07', 'chat08'];

  /// The chat socket of every backend.
  static List<Uri> get endpoints => [for (final host in hosts) Uri.parse('wss://$host.bcccdn.com/websocket')];

  /// Handshake headers; the backend reads `origin`, and needs no cookie.
  static const Map<String, String> handshakeHeaders = {'origin': web, 'user-agent': userAgent};

  /// The room data endpoint, dated so no proxy caches it.
  static Uri roomDataUrl(DateTime now) => RoyalApi.roomDataUrl(now);

  /// Headers of the room data request: the site's own XHR.
  static Map<String, String> roomDataHeaders(String slug) => RoyalApi.roomDataHeaders(slug);

  /// The form body of the room data request; `args[]` repeats, so it cannot
  /// be a map.
  static String roomDataBody(String slug) => RoyalApi.roomDataBody(slug);

  /// The address that answers the picture of [code]: the site's own smile
  /// search, which its chat panel calls for the codes a user uploaded
  /// (`:neznost`, `:open_dk`) — those are not in its built-in table.
  static Uri emoteUrl(String code) => RoyalApi.emoteUrl(code);

  /// Headers of the smile search: an XHR of a desktop browser.
  static Map<String, String> get emoteHeaders => RoyalApi.emoteHeaders;

  /// The picture of [code] out of the smile search's answer: the entry whose
  /// `sh` is exactly [code] (the search matches on a prefix, so `:open_dk`
  /// also answers `:open_dk11`), its `ur` on the picture host.
  static String? emotePicture(String code, Object? body) => RoyalApi.emotePicture(code, body);

  /// The session of [body], or null when the answer is not a success with a
  /// key and a guest name.
  static RoyalChatSession? session(Object? body) {
    if (body is! Map) return null;
    if (body['status'] != 'success') return null;
    final local = body['localData'];
    final user = body['userData'];
    if (local is! Map || user is! Map<String, Object?>) return null;
    final key = _text(local['dataKey']);
    final username = _text(user['username']);
    if (key.isEmpty || username.isEmpty) return null;
    return RoyalChatSession(room: _text(user['chathost']), dataKey: key, guest: guest(user));
  }

  /// The `userData` the web client sends back, built from the answer's guest:
  /// the backend identifies the session by this object, so the `false`
  /// / `public` fields the answer leaves out are filled in.
  ///
  /// The web client also sends `isMobile`/`isMobileLayout` when it runs the
  /// mobile layout; they are left out on purpose. A guest bootstrapped from
  /// `amf.php` alone (no page, no cookie) that claims a mobile session is
  /// never answered — `joinRoom` stays silent on every backend host. The
  /// desktop shape joins.
  static Map<String, Object?> guest(Map<String, Object?> user) {
    final ts = _int(user['ts']);
    return {
      'username': _text(user['username']),
      'displayName': _text(user['displayName']),
      'location': switch (_text(user['location'])) {
        '' => 'China',
        final place => place,
      },
      'chathost': _text(user['chathost']),
      'isRu': user['isRu'] == true,
      'nc': user['nc'] != false,
      'ts': ts ?? DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'isPerformer': false,
      'hasStream': false,
      'isLogged': false,
      'isPayable': false,
      'showType': 'public',
    };
  }

  /// The join frame: the room, the guest of [session] and its key.
  static String joinRoom(int id, String slug, RoyalChatSession session) => jsonEncode({
    'id': id,
    'name': 'joinRoom',
    'args': [slug, session.guest, session.dataKey],
  });

  /// The subscription to the room's public chat.
  static String connect(int id) => jsonEncode({
    'id': id,
    'name': 'ChatModule.connect',
    'args': ['public-chat'],
  });

  /// The keep-alive: the backend's own `ping` command.
  static String heartbeat(int id) => jsonEncode({'id': id, 'name': 'ping', 'args': <Object>[]});

  /// The viewer count: the chat's own user list, whose answer totals the
  /// members and the guests in the room. Read after the chat is joined and
  /// again on every keep-alive, because the server pushes no count of its own.
  static String userList(int id) => jsonEncode({
    'id': id,
    'name': 'ChatModule.syncUserList',
    'args': ['public-chat'],
  });

  /// The concurrent viewers of a user list answer (`totalUsers` + `totalGuests`).
  static int? viewers(Map<Object?, Object?> reply) {
    final members = _int(reply['totalUsers']);
    final guests = _int(reply['totalGuests']);
    if (members == null && guests == null) return null;
    final total = (members ?? 0) + (guests ?? 0);
    return total < 0 ? null : total;
  }

  /// The viewer count as a message.
  static LiveMessage audience(int viewers) => LiveMessage(
    type: LiveMessageType.online,
    userName: '',
    message: '',
    data: LiveAudienceUpdate(kind: LiveAudienceMetricKind.onlineViewers, value: viewers),
    color: LiveMessageColor.white,
  );

  /// The emoticons [text] writes: the site's own codes (`:big01`, `:big_130`,
  /// `:sad`) become pictures of its CDN ([royalEmotes]).
  ///
  /// The site matches a code only on a word boundary, the way the web client
  /// does (`:0` in `12:05` stays text), so the pattern ends every code with
  /// `\b`; the alternation is longest-first so `:big_130` is not read as
  /// `:big_13` followed by `0`.
  static List<LiveEmote> emotes(String text, [Map<String, String> resolved = const {}]) {
    if (text.isEmpty || !text.contains(':')) return const [];
    final seen = <String>{};
    return [
      for (final match in _emotePattern.allMatches(text))
        if (seen.add(match.group(0)!))
          LiveEmote(code: match.group(0)!, url: royalSmilesBase + royalEmotes[match.group(0)!]!),
      // The codes the site answered by name carry their picture already.
      for (final MapEntry(key: code, value: url) in resolved.entries)
        if (seen.add(code) && _codeIn(text, code)) LiveEmote(code: code, url: url),
    ];
  }

  /// Whether [text] writes [code] on a word boundary.
  static bool _codeIn(String text, String code) => RegExp('${RegExp.escape(code)}(?![A-Za-z0-9_])').hasMatch(text);

  /// The emoticon codes of [text] that the site's table does not cover, so
  /// they are asked for by name (`:neznost`, `:open_dk`). A code ends on a
  /// word boundary, the way the web client reads it.
  static Set<String> openCodes(String text) {
    if (text.isEmpty || !text.contains(':')) return const {};
    final codes = <String>{};
    for (final match in _codePattern.allMatches(text)) {
      final code = match.group(0);
      // A name holds a letter: `12:05` is a clock, not a code.
      if (code != null && _letter.hasMatch(code) && !royalEmotes.containsKey(code)) codes.add(code);
    }
    return codes;
  }

  static final RegExp _letter = RegExp('[A-Za-z]');

  /// The pattern of a code as a chat line writes it.
  static final RegExp _codePattern = RegExp(r':[A-Za-z0-9_\-]{2,24}(?![A-Za-z0-9_])');

  static final RegExp _emotePattern = RegExp(
    [
      for (final code in royalEmotes.keys.toList()..sort((a, b) => b.length.compareTo(a.length)))
        '${RegExp.escape(code)}\\b',
    ].join('|'),
  );

  /// Reads one text frame; an unreadable frame carries nothing. [resolved]
  /// holds the pictures the site answered for the codes of this frame, so a
  /// second read of it carries them.
  static RoyalDanmakuFrame decode(String text, {Map<String, String> resolved = const {}}) {
    final Object? body;
    try {
      body = jsonDecode(text);
    } on FormatException {
      return const RoyalDanmakuFrame();
    }
    if (body is! Map) return const RoyalDanmakuFrame();
    final reply = body['result'];
    if (reply is Map) {
      final joined = reply.containsKey('status');
      // The user list answer totals the room's viewers; the connect answer
      // carries the history.
      final viewers = joined ? null : RoyalDanmakuProtocol.viewers(reply);
      if (viewers != null) return RoyalDanmakuFrame(messages: [RoyalDanmakuProtocol.audience(viewers)]);
      final history = reply['history'];
      final messages = history is List
          ? [for (final entry in history) ?_chat(entry, resolved: resolved)]
          : const <LiveMessage>[];
      return RoyalDanmakuFrame(joined: joined, messages: messages, codes: _codesOf(messages, resolved));
    }
    final type = _text(body['type']);
    if (!type.startsWith('ServerMessageEvent:')) return const RoyalDanmakuFrame();
    final payload = body['body'];
    if (payload is! Map<String, Object?>) return const RoyalDanmakuFrame();
    final sentAt = _time(body['ts']);
    return switch (type.substring('ServerMessageEvent:'.length)) {
      'CHAT_INCOMING_MESSAGE' => _frame([?_chat(payload, sentAt: sentAt, resolved: resolved)], resolved),
      'INCOMING_TIP' => RoyalDanmakuFrame(messages: [?_tip(payload, sentAt: sentAt)]),
      'INCOMING_NOTICE' => _frame([?_notice(payload, sentAt: sentAt, resolved: resolved)], resolved),
      'COUNTDOWN_GOAL_UPDATE' => RoyalDanmakuFrame(messages: _goals(payload, sentAt: sentAt)),
      'MODEL_OF_HOUR_WINNER' => RoyalDanmakuFrame(messages: [?_winner(payload, sentAt: sentAt)]),
      _ => const RoyalDanmakuFrame(),
    };
  }

  /// A frame of [messages] and the codes its lines ask the site for.
  static RoyalDanmakuFrame _frame(List<LiveMessage> messages, Map<String, String> resolved) =>
      RoyalDanmakuFrame(messages: messages, codes: _codesOf(messages, resolved));

  /// The codes of [messages] the site's own table does not cover, asked for
  /// once (the ones [resolved] already answered are not).
  static Set<String> _codesOf(List<LiveMessage> messages, Map<String, String> resolved) => {
    for (final message in messages)
      if (message.type == LiveMessageType.chat || message.type == LiveMessageType.notice)
        for (final code in openCodes(message.message))
          if (!resolved.containsKey(code)) code,
  };

  /// A chat line (a push's body or one entry of a history).
  static LiveMessage? _chat(Object? value, {DateTime? sentAt, Map<String, String> resolved = const {}}) {
    if (value is! Map) return null;
    final author = value['author'];
    final user = _user(author is Map<String, Object?> ? author : const {});
    final text = _html(_text(value['message']));
    // Only the public room's lines are read; private shows are not ours.
    final type = _text(value['type']);
    if (text.isEmpty || (type.isNotEmpty && type != 'public-chat')) return null;
    return LiveMessage(
      type: LiveMessageType.chat,
      userName: user.name,
      userId: user.id,
      message: text,
      messageId: _text(value['id']),
      sentAt: sentAt,
      color: LiveMessageColor.white,
      userLevel: user.level,
      userLevelValue: user.levelValue,
      fansName: user.fansName,
      emotes: emotes(text, resolved),
    );
  }

  /// A tip: the token amount, shown as yuan the way the family's other site
  /// does ([LiveGiftUnit.yuan]); the site names no gift, so the line says
  /// 代币 and the number is its count.
  static LiveMessage? _tip(Map<String, Object?> body, {DateTime? sentAt}) {
    final amount = _int(body['a']);
    final from = body['f'];
    final user = _user(from is Map<String, Object?> ? from : const {});
    if (user.name.isEmpty || amount == null || amount <= 0) return null;
    final gift = LiveGift(
      name: '代币',
      id: _text(body['st']),
      count: amount,
      kind: LiveGiftKind.tip,
      unitPrice: 1,
      totalValue: amount,
      unit: LiveGiftUnit.yuan,
    );
    return LiveMessage(
      type: LiveMessageType.gift,
      userName: user.name,
      userId: user.id,
      message: gift.plainText,
      data: gift,
      sentAt: sentAt,
      color: LiveMessageColor.white,
      userLevel: user.level,
      userLevelValue: user.levelValue,
      fansName: user.fansName,
    );
  }

  /// A notice: the site's plain text, or one of its machine notices, which
  /// carry `{"t":…,"m":…}` in `message` exactly as the web chat receives them
  /// — the web takes the `m` line out of them and draws it, so the app does
  /// too (`cb:lovense` is the toy's menu and its answers to a tip, which is
  /// the "#LN#" prefix the web strips).
  ///
  /// What the app leaves out is what the web leaves out of the lines: the
  /// notices that only announce people (`cb:activity`: a follower, a friend),
  /// machine events with no line of their own, and the newsletter's markup.
  static LiveMessage? _notice(Map<String, Object?> body, {DateTime? sentAt, Map<String, String> resolved = const {}}) {
    final raw = _text(body['message']);
    final text = _html(raw.startsWith('{') ? _machine(raw) : raw).trim();
    if (text.isEmpty) return null;
    return LiveMessage(
      type: LiveMessageType.notice,
      userName: _html(_text(body['u'])),
      message: text,
      sentAt: sentAt,
      color: LiveMessageColor.white,
      emotes: emotes(text, resolved),
    );
  }

  /// The line a machine notice carries, or '' for one the chat does not
  /// show.
  static String _machine(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return '';
    }
    if (decoded is! Map<String, Object?>) return '';
    final kind = _text(decoded['t']);
    // A follower or a friend is a person's announcement, not a chat line.
    if (kind == 'cb:activity') return '';
    final line = _text(decoded['m']);
    if (line.isEmpty) return '';
    var text = line;
    // The toy bot's markup: the prefix, the rule it draws, and its API mark.
    if (text.startsWith('#LN#')) text = text.substring('#LN#'.length);
    text = text.replaceAll('#P-API#', '');
    return text.replaceFirst(RegExp('^-+'), '').trim();
  }

  /// The tip goals the site shows under the stream (`COUNTDOWN_GOAL_UPDATE`):
  /// the running one's progress and any goal it just completed, both in the
  /// tips' own unit, yuan. An update the site marks as no news carries none.
  static List<LiveMessage> _goals(Map<String, Object?> body, {DateTime? sentAt}) {
    final messages = <LiveMessage>[];
    void add(String text) => messages.add(
      LiveMessage(
        type: LiveMessageType.notice,
        userName: '',
        message: text,
        sentAt: sentAt,
        color: LiveMessageColor.white,
        data: LiveNoticeKind.system,
      ),
    );
    final completed = body['completedGoals'];
    if (completed is List) {
      for (final entry in completed) {
        if (entry is! Map<String, Object?>) continue;
        final title = _html(_text(entry['description']));
        final total = _int(entry['total']) ?? _int(entry['raised']) ?? 0;
        add('目标「$title」已达成，共 $total 元');
      }
    }
    final current = body['currentGoal'];
    if (current is Map<String, Object?>) {
      final raised = _int(current['raised']);
      final total = _int(current['total']);
      final remain = _int(current['remain']);
      final title = _html(_text(current['description']));
      if (current['isActive'] != false && total != null && total > 0) {
        final name = title.isEmpty ? '' : '「$title」';
        final left = remain != null && remain > 0 ? '，还差 $remain 元' : '';
        add('代币目标$name ${raised ?? 0} / $total 元$left');
      }
    }
    return messages;
  }

  /// The hour's chart place (`MODEL_OF_HOUR_WINNER`), when the site announces
  /// one: its place and the viewers it counted.
  static LiveMessage? _winner(Map<String, Object?> body, {DateTime? sentAt}) {
    final place = _int(body['place']);
    if (place == null || place <= 0) return null;
    final viewers = _int(body['viewersCount']);
    final seen = viewers == null || viewers <= 0 ? '' : '，$viewers 人正在看';
    return LiveMessage(
      type: LiveMessageType.notice,
      userName: '',
      message: '本小时榜第 $place 名$seen',
      sentAt: sentAt,
      color: LiveMessageColor.white,
      data: LiveNoticeKind.system,
    );
  }

  static ({String id, String name, String level, int? levelValue, String fansName}) _user(Map<String, Object?> author) {
    final username = _text(author['username']);
    final display = _html(_text(author['displayName']));
    final role = _text(author['role']);
    final access = _int(author['accessLevel']);
    return (
      id: username,
      name: display.isEmpty ? _html(username) : display,
      // A member's tier is the site's access level, the number only: the
      // panel writes the "Lv." in front of it.
      level: access == null ? '' : '$access',
      levelValue: access,
      // The model's own lines are marked as such, in the fan-badge slot: the
      // level slot is a number, and a word there reads "Lv.主播".
      fansName: role == 'model' ? '主播本人' : '',
    );
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static int? _int(Object? value) => switch (value) {
    final int number => number,
    final double number => number.round(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  /// The frame's `ts` in milliseconds.
  static DateTime? _time(Object? value) {
    final ms = _int(value);
    return ms == null || ms <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// The site escapes its chat text (`&#39;`, `&amp;`), including emotes'
  /// leading space.
  static String _html(String text) {
    if (!text.contains('&')) return text;
    return text
        .replaceAllMapped(RegExp('&#(x?)([0-9a-fA-F]+);'), (match) {
          final code = int.tryParse(match[2]!, radix: match[1]!.isEmpty ? 10 : 16);
          return code == null || code < 1 || code > 0x10FFFF ? match[0]! : String.fromCharCode(code);
        })
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&');
  }
}

/// RoyalCams' public chat over one of the site's chat backends.
final class RoyalDanmakuConnection extends DanmakuSocketConnection<RoyalDanmakuArgs> {
  /// Creates the connection; the HTTP client asks `amf.php` for the guest and the
  /// room key, [connector] replaces `dart:io`'s handshake.
  new({required this._http, super.proxy, SocketConnector? connector, DateTime Function()? now})
    : _now = now ?? DateTime.now,
      super(site: SiteIds.royal, policy: socketPolicy, connector: connector ?? connectIoSocket);

  /// Socket timing: a keep-alive every 30 s and 12 s for the join to be
  /// confirmed (an offline room never confirms it).
  static const DanmakuSocketPolicy socketPolicy = DanmakuSocketPolicy(
    heartbeatInterval: Duration(seconds: 30),
    joinTimeout: Duration(seconds: 12),
    maxReconnects: 3,
  );

  /// Room data requests per connect before giving up.
  static const int roomDataAttempts = 3;

  /// Longest wait for one room data answer.
  static const Duration roomDataTimeout = Duration(seconds: 8);

  static const int _joinId = 1;
  static const int _connectId = 2;

  final LiveHttp _http;
  final DateTime Function() _now;
  _Chat? _chat;
  int _nextId = _connectId + 1;

  /// The pictures the site answered for chat codes, by code, for the run.
  final Map<String, String> _pictures = {};

  /// The codes that answered no picture, so they are not asked again.
  final Set<String> _missingCodes = {};

  /// Frames wait their turn here, so a held line keeps its place.
  Future<void> _queue = Future<void>.value();

  /// How many codes of one line are asked for (a line writes few).
  static const int codesPerLine = 6;

  /// Longest wait for one picture.
  static const Duration pictureTimeout = Duration(seconds: 5);

  static DanmakuSocketTarget _target() =>
      DanmakuSocketTarget(endpoints: RoyalDanmakuProtocol.endpoints, headers: RoyalDanmakuProtocol.handshakeHeaders);

  @override
  @protected
  Future<DanmakuSocketTarget> target(RoyalDanmakuArgs args, DanmakuRun run) async {
    // The slug is asked for as it is: the backend answers its own
    // capitalisation back, and that is the one the join takes.
    final slug = args.slug.trim();
    if (slug.isEmpty) throw const DanmakuStartFailure(DanmakuCloseReason.connectionFailed, detail: 'No room');
    final chat = _chat = _Chat(run, slug);
    final session = await _session(chat);
    if (!run.isActive) return const DanmakuSocketTarget(endpoints: []);
    if (session == null) {
      throw DanmakuStartFailure(DanmakuCloseReason.credentialsUnavailable, detail: chat.lastFailure);
    }
    chat.session = session;
    return _target();
  }

  /// The guest and key of [chat]'s room, or null when none came.
  Future<RoyalChatSession?> _session(_Chat chat) async {
    for (var attempt = 0; attempt < roomDataAttempts; attempt++) {
      if (attempt > 0 && !await chat.run.delay(Duration(milliseconds: 400 * attempt))) return null;
      try {
        final response = await _http.send(
          LiveRequest(
            site: SiteIds.royal,
            url: RoyalDanmakuProtocol.roomDataUrl(_now()),
            method: 'POST',
            headers: RoyalDanmakuProtocol.roomDataHeaders(chat.slug),
            body: utf8.encode(RoyalDanmakuProtocol.roomDataBody(chat.slug)),
            timeout: roomDataTimeout,
            cancel: chat.cancel,
          ),
        );
        if (response.status != 200) {
          chat.lastFailure = 'amf.php answered ${response.status}';
          continue;
        }
        final session = RoyalDanmakuProtocol.session(response.json);
        if (session == null) {
          chat.lastFailure = 'amf.php gave no room key';
          continue;
        }
        return session;
      } on Object catch (error) {
        chat.lastFailure = '$error';
        if (!chat.run.isActive) return null;
      }
    }
    return null;
  }

  _Chat? _of(DanmakuSocketSession session) {
    final chat = _chat;
    return chat != null && identical(chat.run, session.run) ? chat : null;
  }

  @override
  @protected
  void onOpen(DanmakuSocketSession session) {
    final chat = _of(session);
    final data = chat?.session;
    if (chat == null || data == null) return;
    // The join is confirmed by a frame, not by the open socket.
    session.send(RoyalDanmakuProtocol.joinRoom(_joinId, data.room.isEmpty ? chat.slug : data.room, data));
  }

  @override
  @protected
  void onData(DanmakuSocketSession session, Object? data) {
    final chat = _of(session);
    if (chat == null) return;
    chat.socket = session;
    final text = switch (data) {
      final String text => text,
      final List<int> bytes => utf8.decode(bytes, allowMalformed: true),
      _ => null,
    };
    if (text == null) return;
    final frame = RoyalDanmakuProtocol.decode(text);
    if (frame.codes.isEmpty) {
      _emit(session, frame);
      return;
    }
    // The site answers a user's own picture by name; the line waits for that
    // answer, so the chat draws the picture from its first frame, the way
    // bilibili's lines carry theirs. A code the site cannot answer stays text.
    _queue = _queue.then((_) => _resolve(session, chat, text, frame)).catchError((Object _) {});
  }

  /// Sends [frame]'s messages on, and joins the chat when it confirmed the
  /// join.
  void _emit(DanmakuSocketSession session, RoyalDanmakuFrame frame) {
    frame.messages.forEach(session.message);
    if (!frame.joined) return;
    session
      ..ready()
      ..send(RoyalDanmakuProtocol.connect(_connectId))
      // The viewer count comes from the user list, not from a push.
      ..send(RoyalDanmakuProtocol.userList(_nextId++));
  }

  /// Asks the site for the pictures of [frame]'s codes, then reads the frame
  /// once more with them and sends it on.
  Future<void> _resolve(DanmakuSocketSession session, _Chat chat, String text, RoyalDanmakuFrame frame) async {
    await Future.wait([
      for (final code in frame.codes.take(codesPerLine))
        if (!_pictures.containsKey(code) && !_missingCodes.contains(code)) _ask(chat, code),
    ]);
    if (!chat.run.isActive) return;
    _emit(session, RoyalDanmakuProtocol.decode(text, resolved: _pictures));
  }

  /// Asks the site for [code]'s picture: its smile search, read as the picture
  /// host's address, kept for the run (a code it cannot answer is remembered
  /// too, so a busy chat asks once).
  Future<void> _ask(_Chat chat, String code) async {
    try {
      final response = await _http.send(
        LiveRequest(
          site: SiteIds.royal,
          url: RoyalDanmakuProtocol.emoteUrl(code),
          headers: RoyalDanmakuProtocol.emoteHeaders,
          timeout: pictureTimeout,
          cancel: chat.cancel,
        ),
      );
      final picture = response.status == 200 ? RoyalDanmakuProtocol.emotePicture(code, response.text) : null;
      if (picture == null) {
        _missingCodes.add(code);
        return;
      }
      _pictures[code] = picture;
    } on Object {
      _missingCodes.add(code);
    }
  }

  /// Every keep-alive also refreshes the viewer count: the server pushes no
  /// count of its own, and a room's audience moves within the 30 s cadence.
  @override
  void heartbeat() {
    super.heartbeat();
    final chat = _chat;
    final socket = chat?.socket;
    if (chat == null || socket == null || !chat.run.isConnected) return;
    socket.send(RoyalDanmakuProtocol.userList(_nextId++));
  }

  @override
  @protected
  Object? heartbeatFrame(DanmakuSocketSession session) =>
      session.isConnected ? RoyalDanmakuProtocol.heartbeat(_nextId++) : null;

  @override
  @protected
  Future<void> stop() async {
    _chat = null;
    _pictures.clear();
    _missingCodes.clear();
    await super.stop();
  }
}

/// The chat of one run: its room, the request that may still be running and
/// the session the socket joins with.
final class _Chat {
  new(this.run, this.slug) {
    unawaited(run.ended.then((_) => cancel.cancel()));
  }

  final DanmakuRun run;
  final String slug;
  final CancelToken cancel = CancelToken();
  RoyalChatSession? session;
  DanmakuSocketSession? socket;
  String lastFailure = '';
}
