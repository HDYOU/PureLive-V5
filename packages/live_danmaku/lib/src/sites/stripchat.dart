import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_danmaku/src/connection_base.dart';
import 'package:live_danmaku/src/sites/stripchat_shortcodes.dart';
import 'package:live_danmaku/src/socket_connection.dart';
import 'package:meta/meta.dart';

/// Result of parsing one WebSocket frame.
@immutable
final class StripchatFrameResult {
  /// Creates a frame result with its parsed messages and control replies.
  const new({required this.messages, this.respondEmpty = false, this.pingValue});

  /// Messages parsed from this frame, in wire order.
  final List<LiveMessage> messages;

  /// Send a `{}` keepalive reply.
  final bool respondEmpty;

  /// The server's ping value to echo back in a pong frame; null when absent.
  final Object? pingValue;
}

/// Stripchat's public chat over WebSocket (anonymous, token in connect frame).
///
/// Protocol (from the web client):
/// - Connect to `args.websocketUrl` without token in the URL.
/// - On open: send connect frame with token, then subscribe to
///   `newChatMessage@{modelId}`.
/// - The server responds with `subscribed`; client calls `ready`.
/// - Server may send `{}` (keepalive) or `{ping: "..."}` (client replies `{pong: ...}`).
/// - Chat pushes arrive as `{"push":{"channel":"newChatMessage@{id}","pub":{"data":{...}}}}`.
abstract final class StripchatDanmakuProtocol {
  /// WebSocket handshake headers, built from the API host that served the
  /// config so origin/referer match the host the token came from.
  static Map<String, String> headersFor(String apiHost) => {
    'origin': 'https://$apiHost',
    'referer': 'https://$apiHost/',
    'user-agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/138.0.0.0 Safari/537.36',
  };

  /// Heartbeat period (30 s). Client does not send pings; the server-initiated
  /// ping/pong handles liveness.
  static const Duration heartbeatInterval = Duration(seconds: 30);

  /// Connect frame with auth token.
  static String connectFrame(String token) => '{"connect":{"token":"$token"},"id":1}';

  /// Subscribe frame for the model's chat channel.
  static String subscribeFrame(int modelId) => '{"subscribe":{"channel":"newChatMessage@$modelId"},"id":2}';

  /// Pong reply to a server ping.
  static String pongFrame(Object pingValue) => '{"pong":${jsonEncode(pingValue)}}';

  /// Reads one text frame; returns parsed messages and control actions.
  /// A frame may contain several JSON objects separated by newlines; each is
  /// parsed in order. [modelId] is the room's own model id.
  static StripchatFrameResult read(Object? data, [int modelId = 0]) {
    final text = switch (data) {
      final String text => text,
      final List<int> bytes => utf8.decode(bytes, allowMalformed: true),
      _ => null,
    };
    if (text == null || text.length > 256 * 1024) {
      return const StripchatFrameResult(messages: []);
    }
    if (text.trim() == '{}') {
      return const StripchatFrameResult(messages: [], respondEmpty: true);
    }
    final lines = text.split('\n');
    final messages = <LiveMessage>[];
    var respondEmpty = false;
    Object? pingValue;
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line == '{}') {
        respondEmpty = true;
        continue;
      }
      Object? parsed;
      try {
        parsed = jsonDecode(line);
      } on FormatException {
        continue;
      }
      final obj = _object(parsed);
      if (obj.containsKey('ping')) {
        pingValue = obj['ping'];
        continue;
      }
      messages.addAll(_parsePush(obj, modelId: modelId));
    }
    return StripchatFrameResult(messages: messages, respondEmpty: respondEmpty, pingValue: pingValue);
  }

  /// The light-red colour given to the streamer's own chat lines.
  static const LiveMessageColor streamerColor = LiveMessageColor(0xFF, 0x99, 0x99);

  /// Stripchat's fan-club tiers, as the web client names them.
  static const Map<String, String> fanClubNames = {'tier1': 'soldier', 'tier2': 'lord', 'tier3': 'prince'};

  /// Chat-like message types that carry the sender and details.
  static const Set<String> _messageTypes = {
    'text',
    'tip',
    'offlineTip',
    'privateTip',
    'pmPublicTip',
    'pmPrivateTip',
    'pmPrivateTipVr',
    'voucherGift',
    'userSubscribedOnFanClub',
    'newKing',
    'knightAdded',
    'lovense',
    'kiiroo',
    'privateShowLovense',
    'goal',
    'thresholdGoal',
    'goalReached',
    'repeatGoal',
    'epicGoal',
    'thresholdEpicGoal',
    'system',
    'console',
    'userMuted',
    'userBanned',
    'userUnbanned',
    'clearChat',
  };

  static List<LiveMessage> _parsePush(Map<String, Object?> obj, {required int modelId}) {
    final push = _object(obj['push']);
    final pub = _object(push['pub']);
    final data = _object(pub['data']);
    // Real structure: push.pub.data.message contains the actual message.
    // Some frames may place fields directly under data (flat layout).
    final msg = _object(data['message']);
    final container = msg.isNotEmpty ? msg : data;
    if (container.isEmpty) return const [];
    final type = _text(container['type']) ?? '';
    if (!_messageTypes.contains(type)) return const [];
    final userData = _object(container['userData']);
    final details = _object(container['details']);
    final name = (_text(userData['username']) ?? _text(userData['name']) ?? '').trim();
    final userState = _user(userData, details: details, modelId: modelId, fallbackName: name);
    final id = _id(container['id']);
    final sentAt = _time(container['createdAt']);
    switch (type) {
      case 'text':
        final body = _body(details['body']);
        if (userState.name.isEmpty || body.text.isEmpty) return const [];
        return [
          LiveMessage(
            type: LiveMessageType.chat,
            userName: userState.name,
            userId: userState.userId,
            message: body.text,
            messageId: id,
            sentAt: sentAt,
            color: userState.color,
            userLevel: userState.levelText,
            userLevelValue: userState.level,
            fansName: userState.fansName,
            fansLevel: userState.fansLevel,
            emotes: body.emotes,
          ),
        ];
      case 'tip':
      case 'offlineTip':
      case 'privateTip':
      case 'pmPublicTip':
      case 'pmPrivateTip':
      case 'pmPrivateTipVr':
        return _tip(
          container,
          details: details,
          user: userState,
          id: id,
          sentAt: sentAt,
          anonymous: details['isAnonymous'] == true,
        );
      case 'voucherGift':
        return _voucher(container, details: details, user: userState, id: id, sentAt: sentAt);
      case 'userSubscribedOnFanClub':
        return _membership(container, details: details, user: userState, id: id, sentAt: sentAt);
      case 'newKing':
      case 'knightAdded':
        return _rank(container, type: type, details: details, user: userState, id: id, sentAt: sentAt);
      case 'lovense':
      case 'kiiroo':
      case 'privateShowLovense':
        return _toy(container, details: details, user: userState, id: id, sentAt: sentAt, modelId: modelId);
      case 'goal':
      case 'thresholdGoal':
      case 'goalReached':
      case 'repeatGoal':
      case 'epicGoal':
      case 'thresholdEpicGoal':
        return _goal(container, details: details, user: userState, id: id, sentAt: sentAt);
      case 'system':
      case 'console':
        final body = _body(details['body'] ?? container['body']);
        if (body.text.isEmpty) return const [];
        return [
          LiveMessage(
            type: LiveMessageType.notice,
            userName: userState.name,
            userId: userState.userId,
            message: body.text,
            messageId: id,
            sentAt: sentAt,
            color: LiveMessageColor.white,
            data: LiveNoticeKind.system,
            emotes: body.emotes,
          ),
        ];
      case 'clearChat':
        return [
          LiveMessage(
            type: LiveMessageType.retraction,
            userName: '',
            message: '',
            color: LiveMessageColor.white,
            messageId: id,
            sentAt: sentAt,
            data: const LiveRetraction.all(),
          ),
        ];
      case 'userMuted':
      case 'userBanned':
        final bannedId = _id(details['bannedId'] ?? userData['bannedId']);
        if (bannedId.isEmpty) return const [];
        return [
          LiveMessage(
            type: LiveMessageType.retraction,
            userName: '',
            message: '',
            color: LiveMessageColor.white,
            messageId: id,
            sentAt: sentAt,
            data: LiveRetraction.user(bannedId),
          ),
        ];
      default:
        return const [];
    }
  }

  /// A tip/gift: the token amount as a [LiveGift] of kind
  /// [LiveGiftKind.tip], then the words sent with it as a chat line.
  static List<LiveMessage> _tip(
    Map<String, Object?> container, {
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
    required bool anonymous,
  }) {
    final amount = _int(details['amount']) ?? _int(container['amount']) ?? _int(details['tokens']) ?? 0;
    if (amount <= 0) return const [];
    final tipData = _object(details['tipData']);
    final giftMeta = _firstObject([tipData['gift'], tipData['voucher'], tipData['item'], tipData]);
    final giftName =
        _text(details['giftName']) ??
        _text(details['name']) ??
        _text(giftMeta['giftName']) ??
        _text(giftMeta['name']) ??
        '代币';
    final giftId = _id(details['giftId'] ?? details['id'] ?? giftMeta['id']);
    final icon = _https(
      _text(details['giftImage']) ??
          _text(details['iconUrl']) ??
          _text(giftMeta['image']) ??
          _text(giftMeta['iconUrl']),
    );
    final gift = LiveGift(
      name: giftName,
      id: giftId,
      count: amount,
      kind: LiveGiftKind.tip,
      unitPrice: 1,
      totalValue: amount,
      // Product pricing: Stripchat tokens count as yuan for gift tiers.
      unit: LiveGiftUnit.yuan,
      iconUrl: icon,
    );
    final name = anonymous && user.name.isEmpty ? '匿名观众' : user.name;
    final messages = <LiveMessage>[
      LiveMessage(
        type: LiveMessageType.gift,
        userName: name,
        userId: user.userId,
        message: gift.plainText,
        data: gift,
        messageId: id,
        sentAt: sentAt,
        color: user.color,
        userLevel: user.levelText,
        userLevelValue: user.level,
        fansName: user.fansName,
        fansLevel: user.fansLevel,
      ),
    ];
    final words = _body(details['body']);
    if (words.text.isNotEmpty) {
      messages.add(
        LiveMessage(
          type: LiveMessageType.chat,
          userName: name,
          userId: user.userId,
          message: words.text,
          messageId: id.isEmpty ? '' : '$id:words',
          sentAt: sentAt,
          color: user.color,
          userLevel: user.levelText,
          userLevelValue: user.level,
          fansName: user.fansName,
          fansLevel: user.fansLevel,
          emotes: words.emotes,
        ),
      );
    }
    return messages;
  }

  /// A gift voucher (`voucherGift`): the voucher's own name and count when
  /// the payload carries them, otherwise a generic "礼物".
  static List<LiveMessage> _voucher(
    Map<String, Object?> container, {
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
  }) {
    final nested = _firstObject([
      details['voucher'],
      details['giftVoucher'],
      details['gift'],
      container['voucher'],
      container['gift'],
    ]);
    final name =
        _text(details['giftName']) ??
        _text(details['voucherName']) ??
        _text(details['name']) ??
        _text(nested['voucherName']) ??
        _text(nested['name']) ??
        _text(nested['title']) ??
        '礼物';
    final giftId = _id(details['giftId'] ?? details['id'] ?? nested['id']);
    final count = _int(details['count']) ?? _int(details['quantity']) ?? _int(nested['count']) ?? 1;
    final amount = _int(details['amount']) ?? _int(details['tokens']) ?? _int(nested['amount']);
    final icon = _https(
      _text(details['giftImage']) ??
          _text(details['iconUrl']) ??
          _text(nested['image']) ??
          _text(nested['imageUrl']) ??
          _text(nested['iconUrl']),
    );
    final gift = LiveGift(
      name: name,
      id: giftId,
      count: count,
      unitPrice: amount == null ? null : 1,
      totalValue: amount,
      unit: LiveGiftUnit.yuan,
      iconUrl: icon,
    );
    return [
      LiveMessage(
        type: LiveMessageType.gift,
        userName: user.name,
        userId: user.userId,
        message: gift.plainText,
        data: gift,
        messageId: id,
        sentAt: sentAt,
        color: user.color,
        userLevel: user.levelText,
        userLevelValue: user.level,
        fansName: user.fansName,
        fansLevel: user.fansLevel,
      ),
    ];
  }

  /// A fan-club subscription, as the web client's `userSubscribedOnFanClub`.
  static List<LiveMessage> _membership(
    Map<String, Object?> container, {
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
  }) {
    final tier = _text(details['fanClubTier'] ?? details['tier']) ?? user.fanTier;
    final months = _int(details['months']) ?? _int(details['fanClubNumberMonthsOfSubscribed']) ?? 1;
    final gift = LiveGift(
      name: tier.isEmpty ? '粉丝团' : '粉丝团 ${fanClubNames[tier] ?? tier}',
      count: months,
      kind: LiveGiftKind.membership,
    );
    return [
      LiveMessage(
        type: LiveMessageType.gift,
        userName: user.name,
        userId: user.userId,
        message: gift.plainText,
        data: gift,
        messageId: id,
        sentAt: sentAt,
        color: user.color,
        userLevel: user.levelText,
        userLevelValue: user.level,
        fansName: user.fansName,
        fansLevel: user.fansLevel,
      ),
    ];
  }

  /// The King / Knight ranks, which are paid status memberships.
  static List<LiveMessage> _rank(
    Map<String, Object?> container, {
    required String type,
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
  }) {
    final name = type == 'newKing' ? 'King' : 'Knight';
    final amount = _int(details['amount']) ?? _int(container['amount']);
    final gift = LiveGift(
      name: name,
      kind: LiveGiftKind.membership,
      unitPrice: amount == null ? null : 1,
      totalValue: amount,
      unit: LiveGiftUnit.yuan,
    );
    return [
      LiveMessage(
        type: LiveMessageType.gift,
        userName: user.name,
        userId: user.userId,
        message: gift.plainText,
        data: gift,
        messageId: id,
        sentAt: sentAt,
        color: user.color,
        userLevel: user.levelText,
        userLevelValue: user.level,
        fansName: user.fansName,
        fansLevel: user.fansLevel,
      ),
    ];
  }

  /// A Lovense/Kiiroo toy action. The amount, words and client carried by
  /// `lovenseDetails` are used in preference to the outer sender fields.
  static List<LiveMessage> _toy(
    Map<String, Object?> container, {
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
    required int modelId,
  }) {
    final toy = _firstObject([details['lovenseDetails'], details['kiirooDetails'], details['toyDetails']]);
    final detail = _object(toy['detail']);
    final actual = detail.isEmpty ? toy : detail;
    final clientInfo = _firstObject([toy['clientUserInfo'], details['clientUserInfo']]);
    final client = clientInfo.isEmpty
        ? user
        : _user(clientInfo, details: details, modelId: modelId, fallbackName: user.name);
    final power = _powerLabel(
      actual['power'] ??
          actual['vibration'] ??
          actual['specialActualValue'] ??
          actual['strength'] ??
          toy['vibration'] ??
          toy['specialActualValue'] ??
          details['vibration'] ??
          details['specialActualValue'],
    );
    final duration = _int(actual['time']) ?? _int(actual['duration']) ?? 0;
    final amount = _int(actual['amount']) ?? _int(toy['amount']) ?? _int(details['amount']);
    final text = _text(actual['text']) ?? _text(toy['text']) ?? '';
    final parts = <String>[
      if (text.isNotEmpty) text,
      if (amount != null && amount > 0) '$amount 代币',
      if (power.isNotEmpty) power,
      if (duration > 0) '$duration秒',
    ];
    if (client.name.isEmpty || parts.isEmpty) return const [];
    final level = client.level ?? user.level;
    return [
      LiveMessage(
        type: LiveMessageType.notice,
        userName: client.name,
        userId: client.userId,
        message: '${client.name}: ${parts.join(' · ')}',
        messageId: id,
        sentAt: sentAt,
        color: client.color,
        userLevel: level?.toString() ?? '',
        userLevelValue: level,
        fansName: client.fansName,
        fansLevel: client.fansLevel,
        data: LiveNoticeKind.system,
      ),
    ];
  }

  /// Power labels used by the web client. Lovense sends `low`/`medium`/
  /// `high`/`ultraHigh` (or a 1–20 level); Kiiroo also sends special patterns
  /// such as `wave`, `pulse`, `earthquake`, `fireworks`, `random`,
  /// `randomTime`, `giveControl`, `twowaves`, `clear` and `pause`.
  static const Map<String, String> _powerLabels = {
    'low': '低强度',
    'medium': '中强度',
    'high': '高强度',
    'ultrahigh': '超高强度',
    'off': '停止',
    'stop': '停止',
    'wave': '波浪',
    'pulse': '脉冲',
    'earthquake': '地震',
    'fireworks': '烟花',
    'random': '随机',
    'randomtime': '随机时长',
    'givecontrol': '交出控制',
    'twowaves': '双波浪',
    'clear': '清除',
    'pause': '暂停',
  };

  static String _powerLabel(Object? value) {
    final text = (_text(value) ?? (value is num ? value.toString() : '')).trim();
    if (text.isEmpty) return '';
    final lower = text.toLowerCase();
    final direct = _powerLabels[lower];
    if (direct != null) return direct;
    final level = int.tryParse(text);
    if (level == null) return text;
    if (level <= 0) return '停止';
    if (level <= 5) return '低强度';
    if (level <= 10) return '中强度';
    if (level <= 15) return '高强度';
    if (level <= 20) return '超高强度';
    // The web client's percentage presets: 25 / 50 / 75 / 100.
    if (level <= 25) return '低强度';
    if (level <= 50) return '中强度';
    if (level <= 75) return '高强度';
    return '超高强度';
  }

  /// Room goals (`goal`, `thresholdGoal`, `goalReached`, `repeatGoal`) as a
  /// notice, so a threshold update is not silently dropped.
  static List<LiveMessage> _goal(
    Map<String, Object?> container, {
    required Map<String, Object?> details,
    required _StripchatUser user,
    required String id,
    required DateTime? sentAt,
  }) {
    final body = _body(details['body']);
    final goal = _int(details['goal']);
    final parts = <String>[if (body.text.isNotEmpty) body.text, if (goal != null && goal > 0) '目标 $goal'];
    if (parts.isEmpty) return const [];
    return [
      LiveMessage(
        type: LiveMessageType.notice,
        userName: user.name,
        userId: user.userId,
        message: parts.join(' · '),
        messageId: id,
        sentAt: sentAt,
        color: LiveMessageColor.white,
        data: LiveNoticeKind.system,
        emotes: body.emotes,
      ),
    ];
  }

  /// The sender fields shared by chat, gifts and notices.
  static _StripchatUser _user(
    Map<String, Object?> userData, {
    required Map<String, Object?> details,
    required int modelId,
    required String fallbackName,
  }) {
    final fanTier = _text(details['fanClubTier']) ?? '';
    final fanName = fanClubNames[fanTier] ?? fanTier;
    final months = _int(details['fanClubNumberMonthsOfSubscribed']) ?? 0;
    final userId = _id(userData['id']);
    final isStreamer = (modelId > 0 && userId == '$modelId') || userData['isModel'] == true;
    return _StripchatUser(
      name: (_text(userData['username']) ?? _text(userData['name']) ?? fallbackName).trim(),
      userId: userId,
      color: isStreamer ? streamerColor : _color(userData),
      level: _int(_object(userData['userRanking'])['level']),
      fanTier: fanTier,
      fansName: isStreamer ? '主播本人' : (fanName.isEmpty ? '' : '粉丝团'),
      fansLevel: isStreamer ? '' : (months > 0 ? '$fanName $months个月' : fanName),
    );
  }

  static LiveMessageColor _color(Map<String, Object?> user) {
    final raw = _text(user['color']) ?? '';
    if (raw.isEmpty) {
      final numeric = _int(user['color']);
      if (numeric != null && numeric >= 0 && numeric <= 0xFFFFFF) {
        return LiveMessageColor.numberToColor(numeric);
      }
      return LiveMessageColor.white;
    }
    var hex = raw.replaceFirst('#', '');
    if (hex.length == 8) hex = hex.substring(2);
    if (hex.length == 3) hex = '${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
    final value = int.tryParse(hex, radix: 16);
    if (value == null || value < 0 || value > 0xFFFFFF) return LiveMessageColor.white;
    return LiveMessageColor.numberToColor(value);
  }

  static DateTime? _time(Object? value) => switch (value) {
    final int ms when ms > 0 => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
    final String s => _stringTime(s),
    _ => null,
  };

  static DateTime? _stringTime(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;
    final numeric = int.tryParse(text);
    if (numeric != null && numeric > 0) return DateTime.fromMillisecondsSinceEpoch(numeric, isUtc: true);
    return DateTime.tryParse(text);
  }

  /// Text with HTML entities decoded, inline emoticon pictures turned into
  /// [LiveEmote]s, and colon shortcodes such as `:thumbsup:` expanded to
  /// Unicode. Codes backed by an inline `<img>` stay literal so the picture
  /// remains addressable through [LiveEmote].
  static ({String text, List<LiveEmote> emotes}) _body(Object? value) {
    final raw = _text(value) ?? '';
    if (raw.isEmpty) return (text: '', emotes: const []);
    final emotes = <LiveEmote>[];
    final replaced = raw.replaceAllMapped(_imgTag, (match) {
      final tag = match.group(0)!;
      final code = (_attr(tag, 'alt') ?? _attr(tag, 'title') ?? '').trim();
      final src = _attr(tag, 'src');
      final url = src == null ? null : _https(decodeHtmlEntities(src));
      if (code.isNotEmpty && url != null) {
        emotes.add(LiveEmote(code: code, url: url.toString()));
        return code;
      }
      return '';
    });
    final text = _expandShortcodes(
      decodeHtmlEntities(replaced.replaceAll(_htmlTag, '')),
      keep: {for (final emote in emotes) emote.code},
    ).trim();
    return (text: text, emotes: emotes.isEmpty ? const [] : emotes);
  }

  /// Expand standard emoji shortcodes without touching timestamps, URLs or
  /// inline emoticon codes. A non-emoji `:word:` is left as written.
  static String _expandShortcodes(String text, {required Set<String> keep}) {
    if (!text.contains(':')) return text;
    return text.replaceAllMapped(_shortcode, (match) {
      final lead = match.group(1)!;
      final code = match.group(2)!;
      if (keep.contains(code)) return '$lead$code';
      final name = match.group(3)!;
      final emoji = stripchatShortcodes[name] ?? stripchatShortcodes[name.toLowerCase()];
      return '$lead${emoji ?? code}';
    });
  }

  static final RegExp _shortcode = RegExp(r'(^|[^A-Za-z0-9_/])(:([A-Za-z0-9_+-]+):)');
  static final RegExp _imgTag = RegExp(r'<img\b[^>]*>', caseSensitive: false);
  static final RegExp _htmlTag = RegExp('<[^>]*>');

  static String? _attr(String tag, String name) {
    final match = RegExp('$name\\s*=\\s*(["\'])(.*?)\\1', caseSensitive: false, dotAll: true).firstMatch(tag);
    return match?.group(2);
  }

  static Uri? _https(String? value) {
    if (value == null || value.isEmpty) return null;
    final uri = Uri.tryParse(value);
    return uri != null && uri.isScheme('https') && uri.host.isNotEmpty ? uri : null;
  }

  static String? _text(Object? value) => value is String ? value : null;

  static int? _int(Object? value) => switch (value) {
    final int i => i,
    final double d when d.isFinite => d.toInt(),
    final String s => int.tryParse(s),
    _ => null,
  };

  static String _id(Object? value) => switch (value) {
    final int i => '$i',
    final double d when d.isFinite => d.toInt().toString(),
    final String s => s,
    _ => '',
  };

  static Map<String, Object?> _firstObject(List<Object?> values) {
    for (final value in values) {
      final object = _object(value);
      if (object.isNotEmpty) return object;
    }
    return const {};
  }

  static Map<String, Object?> _object(Object? value) {
    if (value is! Map) return const {};
    return {for (final entry in value.entries) '${entry.key}': entry.value};
  }
}

/// Sender fields decoded once per chat, gift or notice.
@immutable
final class _StripchatUser {
  const new({
    required this.name,
    required this.userId,
    required this.color,
    required this.level,
    required this.fanTier,
    required this.fansName,
    required this.fansLevel,
  });

  final String name;
  final String userId;
  final LiveMessageColor color;
  final int? level;
  final String fanTier;
  final String fansName;
  final String fansLevel;

  String get levelText => level?.toString() ?? '';
}

/// Stripchat's danmaku connection: WebSocket with connect+subscribe handshake.
final class StripchatDanmakuConnection extends DanmakuSocketConnection<StripchatDanmakuArgs> {
  /// Creates the connection with the optional proxy and socket connector.
  new({super.proxy, super.connector})
    : super(
        policy: const DanmakuSocketPolicy(heartbeatInterval: StripchatDanmakuProtocol.heartbeatInterval),
        site: 'stripchat',
      );

  String _token = '';
  int _modelId = 0;

  @override
  @protected
  Future<DanmakuSocketTarget> target(StripchatDanmakuArgs args, DanmakuRun run) async {
    _token = args.token;
    _modelId = args.modelId;
    return DanmakuSocketTarget(
      endpoints: [Uri.parse(args.websocketUrl)],
      headers: StripchatDanmakuProtocol.headersFor(args.apiHost),
    );
  }

  @override
  @protected
  void onOpen(DanmakuSocketSession session) {
    session
      ..send(StripchatDanmakuProtocol.connectFrame(_token))
      ..send(StripchatDanmakuProtocol.subscribeFrame(_modelId))
      ..ready();
  }

  @override
  @protected
  void onData(DanmakuSocketSession session, Object? data) {
    final result = StripchatDanmakuProtocol.read(data, _modelId);
    if (result.respondEmpty) session.send('{}');
    final pingValue = result.pingValue;
    if (pingValue != null) session.send(StripchatDanmakuProtocol.pongFrame(pingValue));
    result.messages.forEach(session.message);
  }

  @override
  @protected
  Object? heartbeatFrame(DanmakuSocketSession session) => null;
}
