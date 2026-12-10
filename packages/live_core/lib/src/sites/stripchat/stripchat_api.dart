import 'dart:async';
import 'dart:convert';

import 'package:live_core/src/hls_master.dart';
import 'package:live_core/src/json.dart';
import 'package:live_core/src/live_area.dart';
import 'package:live_core/src/live_room.dart';
import 'package:live_core/src/play_line.dart';
import 'package:live_core/src/site_error.dart';
import 'package:live_net/live_net.dart';
import 'package:meta/meta.dart';

const _site = 'stripchat';
const _web = 'https://zh.virtualtaboo.live';

/// What a danmaku connection needs to join one model's public chat.
@immutable
final class StripchatDanmakuArgs {
  /// Creates the arguments.
  const new({required this.websocketUrl, required this.token, required this.modelId, required this.apiHost});

  /// The WebSocket endpoint URL.
  final String websocketUrl;

  /// Authentication token.
  final String token;

  /// The model's numeric id.
  final int modelId;

  /// The API host that served the config, used for origin/referer headers.
  final String apiHost;

  @override
  bool operator ==(Object other) =>
      other is StripchatDanmakuArgs &&
      other.websocketUrl == websocketUrl &&
      other.token == token &&
      other.modelId == modelId &&
      other.apiHost == apiHost;

  @override
  int get hashCode => Object.hash(websocketUrl, token, modelId, apiHost);

  @override
  String toString() => 'StripchatDanmakuArgs($websocketUrl, model $modelId, host $apiHost)';
}

/// A model's live stream data from the cam endpoint.
@immutable
final class StripchatRoomData {
  /// Creates the data.
  new({
    required this.modelId,
    required this.username,
    required this.streamName,
    required this.master,
    required this.masterUris,
    required this.isLive,
    required this.apiHost,
    this.hlsLines = const [],
  });

  /// The model's numeric id.
  final int modelId;

  /// The model's username (as the platform spells it).
  final String username;

  /// The stream name used in the HLS path.
  final String streamName;

  /// The primary HLS master playlist URI (fastest CDN).
  final Uri master;

  /// All CDN master URIs, ordered fastest first.
  final List<Uri> masterUris;

  /// Whether the model is currently live.
  final bool isLive;

  /// The API host that served the config, used for origin/referer headers.
  final String apiHost;

  /// The playable playlists the cam endpoint named itself (`hlsLines`), in the
  /// order the API listed them. The CDN hosts above can be cold, misrouted or
  /// missing from a config answer that rotated, so these stay the first choice
  /// whenever the platform sends them.
  final List<Uri> hlsLines;
}

/// A model card from the models list endpoint.
@immutable
final class StripchatModel {
  /// Creates the card.
  const new({
    required this.username,
    required this.modelId,
    required this.isLive,
    required this.status,
    required this.viewersCount,
    required this.avatarUrl,
    required this.popularSnapshotTimestamp,
    required this.startedAt,
    required this.title,
    required this.description,
    this.gender = '',
    this.genderGroup = '',
    this.broadcastGender = '',
    this.favoritedCount = 0,
  });

  /// The model's username, the room id.
  final String username;

  /// The model's numeric id.
  final int modelId;

  /// Whether the model is currently live.
  final bool isLive;

  /// The model's status: 'public', 'private' or 'groupShow'.
  final String status;

  /// Current concurrent viewers.
  final int viewersCount;

  /// Avatar URL.
  final String avatarUrl;

  /// Timestamp for the popular snapshot thumbnail.
  final int popularSnapshotTimestamp;

  /// Broadcast start time, null when unknown or offline.
  final DateTime? startedAt;

  /// Room title from `groupShowTopic` (recommend/directory) or `topic`.
  final String title;

  /// User description.
  final String description;

  /// `gender`: 'female', 'males' or 'tranny' as the API spells it.
  final String gender;

  /// `genderGroup`: 'F', 'M' or 'T' when the API sends it.
  final String genderGroup;

  /// `broadcastGender`: 'female', 'male', 'tranny' or 'group'.
  final String broadcastGender;

  /// Favoriters, 0 when the listing omits it.
  final int favoritedCount;
}

/// A model cam detail from the cam endpoint.
@immutable
final class StripchatCam {
  /// Creates the cam data.
  const new({
    required this.modelId,
    required this.username,
    required this.streamName,
    required this.hlsLines,
    required this.pixelatedResolutions,
    required this.isLive,
    required this.status,
    required this.viewersCount,
    required this.avatarUrl,
    required this.popularSnapshotTimestamp,
    required this.startedAt,
    required this.title,
    required this.description,
    required this.introduction,
    required this.notice,
    this.favoritedCount = 0,
    this.gender = '',
    this.genderGroup = '',
    this.broadcastGender = '',
  });

  /// The model's numeric id.
  final int modelId;

  /// The model's username.
  final String username;

  /// The stream name for HLS playback.
  final String streamName;

  /// HLS line URLs, best first.
  final List<String> hlsLines;

  /// Pixelated (low-quality) resolution tags.
  final List<String> pixelatedResolutions;

  /// Whether the model is currently live.
  final bool isLive;

  /// The model's status: 'public', 'private' or 'groupShow'.
  final String status;

  /// Total viewers reported by the user block.
  final int viewersCount;

  /// Avatar URL.
  final String avatarUrl;

  /// Timestamp for the popular snapshot thumbnail.
  final int popularSnapshotTimestamp;

  /// Broadcast start time from `statusChangedAt`, null when unknown.
  final DateTime? startedAt;

  /// Room title from `topic`.
  final String title;

  /// User description.
  final String description;

  /// Room introduction from `cam.userFanClub.description`.
  final String introduction;

  /// Room notice/announcement from `cam.goal.description`.
  final String notice;

  /// People who favorited the model (`user.favoritedCount`), 0 when absent.
  final int favoritedCount;

  /// `gender` from the user block.
  final String gender;

  /// `genderGroup` from the user block; empty when the cam answer omits it.
  final String genderGroup;

  /// `broadcastGender` from the user block.
  final String broadcastGender;

  /// The card fields, taken from the same `user` block.
  StripchatModel toModel() => StripchatModel(
    username: username,
    modelId: modelId,
    isLive: isLive,
    status: status,
    viewersCount: viewersCount,
    avatarUrl: avatarUrl,
    popularSnapshotTimestamp: popularSnapshotTimestamp,
    startedAt: startedAt,
    title: title,
    description: description,
    gender: gender,
    genderGroup: genderGroup,
    broadcastGender: broadcastGender,
  );
}

/// The member groups in a room: all current viewers and the gold/VIP ones.
@immutable
final class StripchatMembers {
  /// Creates the counts.
  const new({required this.total, required this.vip});

  /// Current viewers across guests, spies, invisibles, greens, golds and
  /// regulars.
  final int total;

  /// `golds`: paying members shown as the room's VIPs.
  final int vip;
}

/// Config from `/api/front/v3/config/initial`: CDN hosts and WebSocket info.
@immutable
final class StripchatConfig {
  /// Creates the config.
  const new({
    required this.hlsStreamHosts,
    required this.websocketUrl,
    required this.websocketToken,
    this.hlsStreamHostTimes = const {},
  });

  /// CDN hosts keyed by letter (A, B, C, …) or `primary`.
  final Map<String, String> hlsStreamHosts;

  /// Measured ping.m3u8 response times of the CDN hosts in [hlsStreamHosts],
  /// in milliseconds (host name, not key). A missed probe (timeout, transport
  /// failure or a non-2xx answer) is marked [StripchatApi.probedHostMissed]
  /// so the host sorts after every measured one in [StripchatApi.masterUris].
  final Map<String, int> hlsStreamHostTimes;

  /// WebSocket URL for danmaku.
  final String websocketUrl;

  /// WebSocket authentication token.
  final String websocketToken;
}

/// One video variant entry from a Stripchat HLS master playlist.
@immutable
final class StripchatVariant {
  /// Creates the variant.
  const new({
    required this.height,
    required this.bandwidth,
    required this.frameRate,
    required this.uri,
    required this.codec,
    required this.master,
  });

  /// Video height in pixels.
  final int height;

  /// Bandwidth in bits per second.
  final int bandwidth;

  /// Frame rate, zero when absent.
  final double frameRate;

  /// Variant playlist URI, relative to [master].
  final String uri;

  /// Video codec family (`avc`, `hevc`, `av1`), null when unknown.
  final String? codec;

  /// The master playlist URI this variant belongs to.
  final Uri master;

  /// Resolved absolute URL of this variant against [master].
  String get url => master.resolve(uri).toString();

  @override
  bool operator ==(Object other) =>
      other is StripchatVariant &&
      other.height == height &&
      other.bandwidth == bandwidth &&
      other.uri == uri &&
      other.master == master;

  @override
  int get hashCode => Object.hash(height, bandwidth, uri, master);

  @override
  String toString() => 'StripchatVariant($height, $bandwidth, $uri)';
}

/// Pure parsing of Stripchat responses.
abstract final class StripchatApi {
  /// Desktop Chrome UA.
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/138.0.0.0 Safari/537.36';

  /// Web origin.
  static const String origin = _web;

  /// Every API host: the platform is served from these mirror domains,
  /// all of which answer the same endpoints. The first is canonical (room
  /// links, origin and referer headers).
  static const List<String> apiHosts = ['zh.virtualtaboo.live', 'zh.xhamsterlive.com'];

  /// Public site hosts that room links use, but that do not answer the API
  /// from this client (they redirect or time out); accepted only when parsing
  /// links, never raced for the config.
  static const Set<String> publicHosts = {'stripchat.com', 'www.stripchat.com', 'zh.stripchat.com'};

  /// Canonical API host; the one all generated links point at.
  static const String apiHost = 'zh.virtualtaboo.live';

  /// The `/api/front/v3/config/initial` endpoint on [host], the request raced
  /// across the API hosts to pick the fastest one.
  static Uri configUrl(String host) => Uri.https(host, '/api/front/v3/config/initial');

  /// Whether [host] is an API or public room host (exact or subdomain).
  static bool isApiHost(String host) {
    final lower = host.toLowerCase();
    return apiHosts.any((h) => lower == h || lower.endsWith('.$h')) ||
        publicHosts.any((h) => lower == h || lower.endsWith('.$h'));
  }

  /// Headers of every API request.
  static const Map<String, String> headers = {
    'user-agent': userAgent,
    'accept': 'application/json, text/plain, */*',
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'origin': _web,
    'referer': '$_web/',
  };

  /// Page size for model listings.
  static const int pageSize = 60;

  /// Longest search keyword.
  static const int maxKeywordLength = 50;

  /// Largest answer accepted (2 MiB).
  static const int responseLimit = 2 * 1024 * 1024;

  /// Model username pattern: letters, digits, underscore, hyphen, 1-30 chars.
  static final RegExp _usernamePattern = RegExp(r'^[a-zA-Z0-9_-]{1,30}$');

  /// Site paths that are never models.
  static const Set<String> reservedNames = {
    'webcam',
    'girls',
    'men',
    'couples',
    'trans',
    'strips',
    'search',
    'tags',
    'tag',
    'favorites',
    'following',
    'followers',
    'profile',
    'settings',
    'notifications',
    'messages',
    'login',
    'signup',
    'premium',
    'token',
    'tips',
    'shop',
    'support',
    'help',
    'terms',
    'privacy',
    'about',
    'contact',
    'blog',
    'apps',
    'api',
  };

  /// Whether [name] is a valid model username.
  static bool isUsername(String name) => _usernamePattern.hasMatch(name) && !reservedNames.contains(name.toLowerCase());

  /// The room id is `username?uid=modelId`. Splits [roomId] on `?uid=` and
  /// returns the username plus, when present, the numeric user id. A bare
  /// username (no `?uid=`) gives `userId` null.
  static ({String username, int? userId}) parseRoomId(String roomId) {
    final raw = roomId.trim();
    final index = raw.indexOf('?');
    if (index < 0) {
      return (username: raw, userId: null);
    }
    final username = raw.substring(0, index);
    Map<String, String> query;
    try {
      query = Uri.splitQueryString(raw.substring(index + 1));
    } on FormatException {
      query = const {};
    }
    return (username: username, userId: int.tryParse(query['uid'] ?? ''));
  }

  /// Whether [status] represents a room that is currently on air.
  static bool isLiveStatus(String status) => status == 'public' || status == 'groupShow';

  /// Map [status] to the corresponding restriction.
  static LiveRestriction restrictionFor(String status) => switch (status) {
    'private' => LiveRestriction.private,
    'groupShow' => LiveRestriction.paid,
    _ => LiveRestriction.none,
  };

  /// Parse [value] as a broadcast start time. Accepts an epoch-seconds int or
  /// an ISO-8601 string such as '2026-11-06T11:28:39Z'.
  static DateTime? _parseStartedAt(Object? value) {
    if (value == null) return null;
    if (value is int && value > 0) {
      return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
    }
    if (value is String && value.isNotEmpty) {
      final dt = DateTime.tryParse(value)?.toUtc();
      return dt;
    }
    return null;
  }

  /// The model page URL.
  static String roomPageUrl(String username) => '$_web/$username';

  // Helpers -------------------------------------------------------------------

  static Map<String, dynamic> _root(String body, {required String what, int status = 200}) {
    if (status < 200 || status >= 300) throw const ApiChanged(_site, '');
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      decoded = null;
    }
    if (decoded is! Map<String, dynamic>) throw ApiChanged(_site, '$what: not a JSON object');
    return decoded;
  }

  static Map<String, dynamic>? _object(Object? value) => value is Map<String, dynamic> ? value : null;

  static List<Object?> _list(Object? value) => value is List ? value.cast<Object?>() : const [];

  static String _snippet(String body) {
    final text = body.trim().replaceAll(RegExp(r'\s+'), ' ');
    return text.length <= 80 ? text : '${text.substring(0, 80)}…';
  }

  // Config --------------------------------------------------------------------

  /// `/api/front/v3/config/initial`: CDN hosts and WebSocket configuration.
  static StripchatConfig config(String body, {int status = 200}) {
    final root = _root(body, what: 'config', status: status);
    final initial = _object(root['initial']) ?? {};
    final common = _object(initial['common']) ?? {};
    final client = _object(initial['client']) ?? {};
    // Primary host from `hlsStreamHost` always comes first.
    final primaryHost = jsonString(common['hlsStreamHost']) ?? '';
    final hostsRaw = _object(common['hlsStreamHosts']) ?? {};
    final hlsStreamHosts = <String, String>{};
    if (primaryHost.isNotEmpty) hlsStreamHosts['primary'] = primaryHost;
    for (final MapEntry(:key, :value) in hostsRaw.entries) {
      if (value is String && value.isNotEmpty && !hlsStreamHosts.containsValue(value)) {
        hlsStreamHosts[key] = value;
      }
    }
    final wsClient = _object(client['websocket']) ?? {};
    final websocketUrl = jsonString(wsClient['url']) ?? '';
    final websocketToken = jsonString(wsClient['token']) ?? '';
    return StripchatConfig(hlsStreamHosts: hlsStreamHosts, websocketUrl: websocketUrl, websocketToken: websocketToken);
  }

  /// Probe the distinct hosts of [hosts] in parallel over [http] and return
  /// the response time in milliseconds of each host that answered 2xx; a
  /// host that times out (10 s), fails on the transport or answers
  /// non-2xx is marked [probedHostMissed] so [masterUris] keeps it last.
  static Future<Map<String, int>> hlsStreamHostTimes(LiveHttp http, Map<String, String> hosts) async {
    final distinct = <String, bool>{};
    for (final host in hosts.values) {
      if (host.isNotEmpty) distinct[host] = true;
    }
    Future<(String, int)> probe(String host) async {
      final sw = Stopwatch()..start();
      try {
        final opened = await http.open(
          LiveRequest(site: _site, url: cdnPingUri(host), headers: headers, timeout: const Duration(seconds: 10)),
        );
        await opened.discard();
        sw.stop();
        if (opened.isSuccess) return (host, sw.elapsedMilliseconds);
      } on Exception {
        // A failed probe keeps the host playable, ranked last.
      }
      return (host, probedHostMissed);
    }

    final results = await Future.wait([for (final host in distinct.keys) probe(host)]);
    return {for (final result in results) result.$1: result.$2};
  }

  // Catalog -------------------------------------------------------------------

  /// The four top-level sections and their areas. Area ids are the platform's
  /// own `primaryTag`/`filterGroupTags` values where one exists, so a followed
  /// area keeps the same identity and query across catalogue refreshes.
  static List<LiveCategory> catalog() => [
    LiveCategory(
      id: 'girls',
      name: '女生',
      children: [
        _area('girls', '女生', 'girls', '全部女生'),
        _area('girls', '女生', 'recommended', '直播推荐'),
        _area('girls', '女生', 'mobile', '竖屏直播'),
        _area('girls', '女生', 'tagLanguageChinese', '中文直播'),
        _area('girls', '女生', 'tagLanguageJapanese', '日本直播'),
        _area('girls', '女生', 'tagLanguageKorean', '韩国直播'),
        _area('girls', '女生', 'tagLanguageRussianSpeaking', '俄罗斯直播'),
        _area('girls', '女生', 'asmr', 'ASMR直播'),
        _area('girls', '女生', 'doCosplay', 'COS直播'),
        _area('girls', '女生', 'ageTeen', '青少年直播'),
        _area('girls', '女生', 'doPublicPlace', '户外直播'),
        _area('girls', '女生', 'autoTagNew', '新人直播'),
        _area('girls', '女生', 'autoTagInteractiveToy', '互动玩具'),
      ],
    ),
    LiveCategory(id: 'men', name: '男生', children: [_area('men', '男生', 'men', '全部男生')]),
    LiveCategory(id: 'trans', name: '变性', children: [_area('trans', '变性', 'trans', '全部变性')]),
    LiveCategory(id: 'couples', name: '情侣', children: [_area('couples', '情侣', 'couples', '全部情侣')]),
  ];

  static LiveArea _area(String section, String sectionName, String id, String name) =>
      LiveArea(platform: _site, areaType: section, typeName: sectionName, areaId: id, areaName: name);

  // Directory -----------------------------------------------------------------

  /// The `hasRecommendedModels` flag in the root of a `/api/front/models`
  /// response: true while the server has another page of recommendations.
  static bool hasRecommendedModels(String body, {int status = 200}) =>
      _root(body, what: 'models', status: status)['hasRecommendedModels'] == true;

  /// `/api/front/models`: live model cards by viewers, one per page.
  static List<StripchatModel> modelsList(String body, {int status = 200}) {
    final root = _root(body, what: 'models', status: status);
    final rows = _list(root['models']);
    if (rows.isEmpty) return const [];
    final models = <String, StripchatModel>{};
    for (final raw in rows) {
      if (_modelRow(raw) case final model?) {
        models[model.username.toLowerCase()] = model;
      }
    }
    return List.unmodifiable(models.values);
  }

  /// The `/api/front/guests/watch-history` endpoint: batch model cards keyed
  /// by numeric id, one list per batch of up to [watchHistoryBatchSize].
  static Uri watchHistoryUrl(String host, List<int> modelIds) {
    final query = <String, String>{
      for (var i = 0; i < modelIds.length; i++) 'modelsIds[$i]': '${modelIds[i]}',
      'keepSorting': '1',
      'limit': '${watchHistoryBatchSize}',
      'offset': '0',
    };
    return Uri.https(host, '/api/front/guests/watch-history', query);
  }

  /// Maximum models per watch-history batch request.
  static const int watchHistoryBatchSize = 60;

  /// Split [modelIds] into batches of at most [watchHistoryBatchSize].
  static List<List<int>> watchHistoryBatches(List<int> modelIds) {
    final ids = modelIds.toSet().toList();
    final batches = <List<int>>[];
    for (var i = 0; i < ids.length; i += watchHistoryBatchSize) {
      batches.add(ids.sublist(i, i + watchHistoryBatchSize > ids.length ? ids.length : i + watchHistoryBatchSize));
    }
    return batches;
  }

  /// Parse one `/api/front/guests/watch-history` answer into model cards.
  /// Same row shape as [modelsList]; returns an empty list on a bad answer so
  /// one batch failing never wipes the confirmed rooms of the other batches.
  static List<StripchatModel> modelsWatchHistory(String body, {int status = 200}) {
    if (status < 200 || status >= 300) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return const [];
    }
    if (decoded is! Map<String, dynamic>) return const [];
    final rows = _list(decoded['models']);
    if (rows.isEmpty) return const [];
    return [
      for (final row in rows)
        if (_modelRow(row) case final model?) model,
    ];
  }

  /// One model row from a model-listing endpoint, or null when the row is
  /// not a usable model card (bad username or id).
  static StripchatModel? _modelRow(Object? raw) {
    final m = _object(raw);
    if (m == null) return null;
    final username = jsonString(m['username'])?.trim();
    if (username == null || username.isEmpty || !isUsername(username)) return null;
    final id = jsonInt(m['id']);
    if (id == null || id <= 0) return null;
    final isLive = m['isLive'] == true;
    final statusStr = jsonString(m['status']) ?? 'public';
    final viewers = jsonInt(m['viewersCount']) ?? 0;
    final avatar = normalizeImageUrl(m['avatarUrl'] ?? '');
    final snapshotTs = jsonInt(m['popularSnapshotTimestamp']) ?? 0;
    final startedAt = _parseStartedAt(m['statusChangedAt'] ?? m['startTime']);
    final title = (jsonString(m['groupShowTopic']) ?? '').isNotEmpty
        ? jsonString(m['groupShowTopic'])!
        : (jsonString(m['topic']) ?? '');
    final description = decodeHtmlEntities(jsonString(m['description']) ?? '');
    return StripchatModel(
      username: username,
      modelId: id,
      isLive: isLive,
      status: statusStr,
      viewersCount: viewers,
      avatarUrl: avatar,
      popularSnapshotTimestamp: snapshotTs,
      startedAt: startedAt,
      title: title,
      description: description,
      gender: jsonString(m['gender']) ?? '',
      genderGroup: jsonString(m['genderGroup']) ?? '',
      broadcastGender: jsonString(m['broadcastGender']) ?? '',
      favoritedCount: jsonInt(m['favoritedCount']) ?? 0,
    );
  }

  /// A single model card from the models endpoint.
  static StripchatModel modelCard(String body, {int status = 200}) {
    final root = _root(body, what: 'model-card', status: status);
    final row = _object(root['model']);
    final model = _modelRow(row);
    if (model == null) throw ApiChanged(_site, 'model-card: no model (${_snippet(body)})');
    return model;
  }

  // Cam detail ----------------------------------------------------------------

  /// `/api/front/v2/models/{uid}/cam`: the model's stream data.
  static StripchatCam camDetail(String body, {required int modelId, int status = 200}) {
    final root = _root(body, what: 'cam', status: status);
    final userRoot = _object(root['user']) ?? {};
    final user = _object(userRoot['user']) ?? userRoot;
    final cam = _object(root['cam']) ?? {};
    final uid = jsonInt(user['id']);
    if (uid != modelId) throw ApiChanged(_site, 'cam: model id mismatch (${_snippet(body)})');
    final username = jsonString(user['username'])?.trim() ?? '';
    if (username.isEmpty) throw ApiChanged(_site, 'cam: no username (${_snippet(body)})');
    final isLive = user['status'] == 'public' || user['status'] == 'groupShow' || (root['user']?['isLive'] == true);
    final statusStr = jsonString(user['status']) ?? 'offline';
    final viewers = jsonInt(user['viewersCount']) ?? 0;
    final avatar = normalizeImageUrl(user['avatarUrl'] ?? '');
    final snapshotTs = jsonInt(user['snapshotTimestamp']) ?? jsonInt(user['popularSnapshotTimestamp']) ?? 0;
    final startedAt = _parseStartedAt(user['statusChangedAt']);
    final topicFallback = (jsonString(cam['topic']) ?? '').isNotEmpty
        ? jsonString(cam['topic'])!
        : (jsonString(user['topic']) ?? '');
    final description0 = decodeHtmlEntities(jsonString(user['description']) ?? '');
    final gender = jsonString(user['gender']) ?? jsonString(userRoot['gender']) ?? '';
    final genderGroup = jsonString(user['genderGroup']) ?? jsonString(userRoot['genderGroup']) ?? '';
    final broadcastGender = jsonString(user['broadcastGender']) ?? jsonString(userRoot['broadcastGender']) ?? '';
    final favoritedCount = jsonInt(user['favoritedCount']) ?? jsonInt(userRoot['favoritedCount']) ?? 0;
    final userFanClub = _object(cam['userFanClub']) ?? _object(user['userFanClub']) ?? {};
    final introduction = decodeHtmlEntities(jsonString(userFanClub['description']) ?? '');
    final goal = _object(cam['goal']) ?? {};
    final goalText = decodeHtmlEntities(jsonString(goal['description']) ?? '');
    final offlineStatus = jsonString(user['offlineStatus']) ?? '';
    final title = goalText.isNotEmpty ? goalText : topicFallback;
    // Join parts with a line break; drop blanks so no stray separators.
    final description = <String>[topicFallback, description0].where((part) => part.isNotEmpty).join('\n');
    final notice = <String>[goalText, offlineStatus].where((part) => part.isNotEmpty).join('\n');
    // The cam answer can leave `streamName` empty (a model whose channel has
    // no name yet, and some mobile answers); the platform's HLS path then
    // carries the numeric model id in its place, so fall back to that rather
    // than reporting a live room with nothing to play.
    final named = (jsonString(cam['streamName']) ?? '').trim();
    final streamName = named.isEmpty ? '$uid' : named;
    // `hlsLines` holds either the playlist URL itself or an object naming it
    // (`url`); both shapes are in the wild, so take whichever arrives.
    final hlsLines = <String>[];
    for (final raw in _list(cam['hlsLines'])) {
      final text = raw is String ? jsonString(raw) : jsonString(_object(raw)?['url']);
      final line = text?.trim() ?? '';
      if (line.isNotEmpty) hlsLines.add(line);
    }
    final pixelated = [
      for (final raw in _list(cam['pixelatedResolutions']))
        if (raw is String && raw.isNotEmpty) raw,
    ];
    return StripchatCam(
      modelId: uid!,
      username: username,
      streamName: streamName,
      hlsLines: hlsLines,
      pixelatedResolutions: pixelated,
      isLive: isLive,
      status: statusStr,
      viewersCount: viewers,
      avatarUrl: avatar,
      popularSnapshotTimestamp: snapshotTs,
      startedAt: startedAt,
      title: title,
      description: description,
      introduction: introduction,
      notice: notice,
      favoritedCount: favoritedCount,
      gender: gender,
      genderGroup: genderGroup,
      broadcastGender: broadcastGender,
    );
  }

  // Search --------------------------------------------------------------------

  /// `/api/front/v4/models/search/suggestion`: matching models.
  /// The response wraps the list in an object: `{"models": [...]}`.
  static List<StripchatModel> searchModels(String body, {int status = 200}) {
    if (status < 200 || status >= 300) throw ApiChanged(_site, 'search: HTTP $status');
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map) {
      decoded = decoded['models'];
    }
    final rows = decoded is List ? decoded : const <dynamic>[];
    if (rows.isEmpty) return const [];
    final models = <String, StripchatModel>{};
    for (final raw in rows) {
      // Search rows prefer `topic` for the title, the listing helpers use
      // `groupShowTopic`; parse via the shared row then override the title.
      if (_modelRow(raw) case final model?) {
        final topic = jsonString(_object(raw)?['topic']);
        models[model.username.toLowerCase()] = topic != null && topic.isNotEmpty
            ? StripchatModel(
                username: model.username,
                modelId: model.modelId,
                isLive: model.isLive,
                status: model.status,
                viewersCount: model.viewersCount,
                avatarUrl: model.avatarUrl,
                popularSnapshotTimestamp: model.popularSnapshotTimestamp,
                startedAt: model.startedAt,
                title: topic,
                description: model.description,
              )
            : model;
      }
    }
    return List.unmodifiable(models.values);
  }

  // Members -------------------------------------------------------------------

  /// `/api/front/v2/models/{uid}/members`: the per-group counts behind the
  /// room's viewer figure. Null when the response cannot be parsed.
  static StripchatMembers? members(String body, {int status = 200}) {
    if (status < 200 || status >= 300) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final map = decoded;
    final groups = ['guests', 'spies', 'invisibles', 'greens', 'golds', 'regulars'];
    final list = map['members'] is List ? map['members'] as List : null;
    final hasGroup = groups.any((key) => jsonInt(map[key]) != null);
    if (!hasGroup && list == null) return null;
    var sum = 0;
    for (final key in groups) {
      final value = jsonInt(map[key]);
      if (value != null && value > 0) sum += value;
    }
    // Some answers only carry the sampled member list, without the per-group
    // totals. Fall back to its length instead of showing zero.
    final total = sum > 0 ? sum : list?.length ?? 0;
    // `golds` are the platform's paying/VIP members. When the answer only has
    // the sampled list, count their gold badge instead.
    final golds = jsonInt(map['golds']);
    final vip =
        golds ??
        (list == null
            ? 0
            : list.where((row) {
                final user = _object(_object(row)?['user']);
                return user?['isGold'] == true;
              }).length);
    return StripchatMembers(total: total, vip: vip < 0 ? 0 : vip);
  }

  /// The room's current viewer total, or 0 when the answer is unusable.
  static int membersCount(String body, {int status = 200}) => members(body, status: status)?.total ?? 0;

  // Streams -------------------------------------------------------------------

  /// Parse an HLS master playlist into variant entries.
  static List<StripchatVariant> parseVariants(String body, {required Uri master, int status = 200}) {
    if (status == 404) throw const StreamUnavailable(_site, 'master playlist: HTTP 404');
    if (status < 200 || status >= 300) throw ApiChanged(_site, 'master: HTTP $status');
    final List<HlsStreamInf> entries;
    try {
      entries = HlsStreamInf.read(body);
    } on FormatException {
      throw ApiChanged(_site, 'master: not a playlist (${_snippet(body)})');
    }
    final variants = <StripchatVariant>[];
    for (final entry in entries) {
      final attrs = entry.attributes();
      final uri = entry.uri;
      if (uri == null) continue;
      final resolution = attrs['RESOLUTION'] ?? '';
      final heightMatch = RegExp(r'x(\d+)').firstMatch(resolution);
      final height = heightMatch == null ? 0 : int.parse(heightMatch.group(1)!);
      final bandwidth = int.tryParse(attrs['BANDWIDTH'] ?? '') ?? 0;
      final frameRate = double.tryParse(attrs['FRAME-RATE'] ?? '') ?? 0;
      if (bandwidth <= 0 || height <= 0) continue;
      variants.add(
        StripchatVariant(
          height: height,
          bandwidth: bandwidth,
          frameRate: frameRate,
          uri: uri,
          codec: _extractCodec(attrs['CODECS']),
          master: master,
        ),
      );
    }
    if (variants.isEmpty) throw const ApiChanged(_site, 'master: no valid variant');
    return variants;
  }

  /// Build qualities from parsed variants, one per unique height (best bandwidth first).
  static List<LivePlayQuality> qualitiesFromVariants(List<StripchatVariant> variants, {required String username}) {
    final grouped = <int, StripchatVariant>{};
    for (final v in variants) {
      final existing = grouped[v.height];
      if (existing == null || v.bandwidth > existing.bandwidth) grouped[v.height] = v;
    }
    return [
      for (final entry in grouped.entries.toList()..sort((a, b) => b.key.compareTo(a.key)))
        LivePlayQuality(
          quality: '${entry.value.height}p',
          id: '${entry.value.height}',
          data: _buildLines(entry.value, username: username),
          sort: entry.value.height * 10000000 + entry.value.bandwidth,
          codec: entry.value.codec,
        ),
    ];
  }

  static List<LivePlayLine> _buildLines(StripchatVariant variant, {required String username}) => [
    LivePlayLine(
      variant.url,
      headers: {'user-agent': headers['user-agent']!, 'origin': origin, 'referer': '${roomPageUrl(username)}/'},
      format: StreamFormat.hls,
      codec: variant.codec,
    ),
  ];

  /// Extract video codec family from an HLS `CODECS` attribute string.
  static String? _extractCodec(String? codecs) {
    if (codecs == null || codecs.isEmpty) return null;
    for (final c in codecs.toLowerCase().split(',')) {
      final name = c.trim();
      if (name.startsWith('avc1') || name.startsWith('avc3')) return 'avc';
      if (name.startsWith('hev1') || name.startsWith('hevc')) return 'hevc';
      if (name.startsWith('av01')) return 'av1';
    }
    return null;
  }

  /// Build the primary HLS master URI from a stream name and CDN host.
  static Uri masterUri(String streamName, String cdnHost) => Uri.parse(
    'https://edge-hls.$cdnHost/hls/$streamName/master/${streamName}_auto.m3u8?preferredVideoCodec=av1&psch=v2&pkey=bXorqTB5ZhP5FcpX',
  );

  /// Liveness/latency probe endpoint on a CDN host: all edge-hls CDNs
  /// serve a static `ping.m3u8` that answers fast with a small body.
  static Uri cdnPingUri(String cdnHost) => Uri.https('edge-hls.$cdnHost', '/ping.m3u8');

  /// Extract the CDN host from an edge-hls master URI (`edge-hls.<host>`).
  static String? cdnHostOf(Uri master) {
    final h = master.host;
    if (!h.startsWith('edge-hls.')) return null;
    return h.substring('edge-hls.'.length);
  }

  /// Fallback CDN hosts when the probe missed every config host (or the
  /// config gives no usable host), so a stream line always survives.
  static const List<String> fallbackCdnHosts = [
    'doppiocdn.org',
    'doppiocdn.com',
    'doppiocdn1.com',
    'doppiocdn.media',
    'doppiocdn.net',
    'doppiocdn.live',
  ];

  /// A host that answered the ping probe. 0 ms (instant) is the fastest;
  /// a higher value is slower.
  static const int probedHostInstant = 0;

  /// A host whose probe was missed (timeout, transport failure or a
  /// non-2xx answer); it sorts after every measured host in
  /// [StripchatConfig.hlsStreamHostTimes].
  static const int probedHostMissed = -1;

  /// The config with its [StripchatConfig.hlsStreamHostTimes] measured:
  /// every distinct host in [config].hlsStreamHosts is probed with
  /// [cdnPingUri] in parallel, the probed times are carried on the answer and
  /// every missed host falls back to [fallbackCdnHosts].
  static Future<StripchatConfig> probed(LiveHttp http, StripchatConfig config) async {
    final times = await hlsStreamHostTimes(http, config.hlsStreamHosts);
    return withFallbackCdnHosts(config, times: times);
  }

  /// The config hosts with every distinct host [times] missed filled with
  /// the fallback [fallback] CDNs, so an all-failed probe still yields
  /// playable lines.
  static StripchatConfig withFallbackCdnHosts(
    StripchatConfig config, {
    List<String> fallback = fallbackCdnHosts,
    Map<String, int> times = const {},
  }) {
    final configHosts = <String, bool>{};
    config.hlsStreamHosts.values.where((host) => host.isNotEmpty).forEach((host) => configHosts[host] = true);
    final hostTimes = <String, int>{...config.hlsStreamHostTimes, ...times};
    final missing = [
      for (final host in configHosts.keys)
        if (!hostTimes.containsKey(host)) host,
    ];
    final merged = <String, int>{...hostTimes, ...times};
    // The config hosts keep their probed times; missed ones fall back to
    // their entry in [fallback], when any.
    for (final host in missing) {
      if (fallback.contains(host)) merged[host] = times[host] ?? probedHostMissed;
    }
    // The config hosts, plus the fallback CDNs that no config host or probe
    // covered, keep the stream playable when the probe missed the config
    // hosts; the unmeasured ones carry [probedHostInstant] so they still
    // rank before a missed one.
    final mergedHosts = <String, String>{...config.hlsStreamHosts};
    var fallbackOrder = mergedHosts.length;
    for (final host in fallback) {
      if (mergedHosts.containsKey(host) || hostTimes.containsKey(host)) continue;
      mergedHosts['fallback$fallbackOrder'] = host;
      fallbackOrder++;
      merged.putIfAbsent(host, () => times[host] ?? probedHostInstant);
    }
    return StripchatConfig(
      hlsStreamHosts: mergedHosts,
      hlsStreamHostTimes: Map.unmodifiable(merged),
      websocketUrl: config.websocketUrl,
      websocketToken: config.websocketToken,
    );
  }

  /// The absolute `https` URIs among a cam answer's `hlsLines`, the playlists
  /// the API names itself. Anything relative, non-https or blank is dropped: the room
  /// page cannot resolve it and a stale line would only delay the CDN hosts.
  static List<Uri> directUris(List<String> lines) {
    final uris = <Uri>[];
    for (final raw in lines) {
      final text = raw.trim();
      if (text.isEmpty) continue;
      final uri = Uri.tryParse(text);
      if (uri == null || !uri.isScheme('https') || uri.host.isEmpty) continue;
      uris.add(uri);
    }
    return uris;
  }

  /// Build all CDN HLS master URIs from the stream name and the probed config
  /// hosts, ordered by measured response time: fastest first, a tie keeps the
  /// config order (primary, then the remaining keys), and a missed probe
  /// ranks last.
  static List<Uri> masterUris(String streamName, StripchatConfig config) {
    final entries = <(String host, String key, int time)>[];
    final index = <String, int>{};
    var order = 0;
    for (final entry in config.hlsStreamHosts.entries) {
      if (entry.value.isEmpty) continue;
      final time = config.hlsStreamHostTimes[entry.value] ?? probedHostMissed;
      if (!index.containsKey(entry.value)) index[entry.value] = order++;
      entries.add((entry.value, entry.key, time));
    }
    // Collapse duplicate hosts, keeping the first config key per host.
    final byHost = <String, (String key, int time)>{};
    for (final entry in entries) {
      byHost.putIfAbsent(entry.$1, () => (entry.$2, entry.$3));
    }
    final collapsed = [for (final entry in byHost.entries) (entry.key, entry.value.$1, entry.value.$2)];
    collapsed.sort((a, b) {
      final at = a.$3;
      final bt = b.$3;
      final aMissed = at == probedHostMissed;
      final bMissed = bt == probedHostMissed;
      if (aMissed != bMissed) return aMissed ? 1 : -1;
      if (!aMissed) {
        final cmp = at.compareTo(bt);
        if (cmp != 0) return cmp;
      }
      // Ties keep the config order: primary, then the keys sorted.
      final ai = index[a.$1]!;
      final bi = index[b.$1]!;
      if (ai != bi) return ai.compareTo(bi);
      return a.$2.compareTo(b.$2);
    });
    return [for (final entry in collapsed) masterUri(streamName, entry.$1)];
  }

  /// Thumbnail URL for a model.
  static String thumbnailUrl(int snapshotTimestamp, String modelId) =>
      'https://img.doppiocdn.live/thumbs/$snapshotTimestamp/${modelId}_webp';

  /// Avatar URL for a model.
  static String avatarUrl(String raw) => normalizeImageUrl(raw);
}
