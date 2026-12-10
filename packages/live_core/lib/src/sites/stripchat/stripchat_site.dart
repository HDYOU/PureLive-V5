import 'dart:async';
import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_core/src/sites/stripchat/stripchat_api.dart';
import 'package:live_net/live_net.dart';

const _site = 'stripchat';

/// The Stripchat adapter.
///
/// Anonymous and read-only. Stripchat's API is public, no cookie needed.
/// Room ids are model usernames (case-insensitive, as the platform matches
/// them). The catalog has four sections with platform-tag area ids. Lists come
/// from `/api/front/v2/models` (recommendations) or filtered by sort tag.
/// Search reads suggestion matches. Room entry asks the user ID, then the
/// cam detail and config (for CDN hosts and WebSocket); stream qualities and
/// playback lines are resolved on demand, fetching every CDN master in
/// parallel rather than one at a time.
///
/// The platform answers from several mirror domains ([StripchatApi.apiHosts]);
/// a first request races them all on the config endpoint and every API call
/// afterwards is pinned to the fastest host that answered.
final class StripchatSite extends LiveSite
    with LiveSiteLinks
    implements
        LiveSiteRoomRefresher,
        LiveSiteFollowBatchRefresher,
        LiveSiteFollowBatchPolicy,
        LiveSiteRecordRoomResolver,
        LivePlayUrlResolver,
        LivePlayRecoveryResolver,
        LiveSiteDirectoryPager,
        LiveCancellableSearch {
  /// Creates the adapter; [hosts] are raced for the fastest, defaulting to
  /// [StripchatApi.apiHosts].
  new(this.http, [List<String>? hosts]) : _hosts = List.unmodifiable(hosts ?? StripchatApi.apiHosts);

  /// Transport.
  final LiveHttp http;

  /// API hosts raced on the first request.
  final List<String> _hosts;

  /// The host picked by the config race, shared by concurrent callers.
  Future<String>? _hostFuture;

  /// The probed config (CDN hosts with measured response times), resolved
  /// once and shared by every later room entry.
  Future<StripchatConfig>? _probedFuture;

  @override
  String get id => _site;

  @override
  String get name => 'Strip直播';

  int? get maxFollowBatchSize => 50;

  // Requests ------------------------------------------------------------------

  Future<LiveResponse> _get(Uri url, {CancelToken? cancel, bool failover = true}) async {
    try {
      return await http.send(LiveRequest(site: _site, url: url, headers: StripchatApi.headers, cancel: cancel));
    } on TransportFailure catch (failure) {
      if (failure.reason == TransportReason.cancelled) rethrow;
      // A mirror that drops out mid-session hands the next call to another
      // one rather than failing the room; the switch sticks for later calls.
      final next = failover ? _failoverHost(url.host) : null;
      if (next != null) {
        _hostFuture = Future<String>.value(next);
        return await _get(url.replace(host: next), cancel: cancel, failover: false);
      }
      throw NetworkFailure(_site, failure.toString());
    }
  }

  /// Another API host to retry [host] on, or null when [host] is not one of
  /// the mirrors in use or there is no other one.
  String? _failoverHost(String host) {
    final index = _hosts.indexOf(host);
    if (index < 0 || _hosts.length < 2) return null;
    return _hosts[(index + 1) % _hosts.length];
  }

  /// Build [path] against [host].
  Uri _api(String host, String path, [Map<String, String>? query]) => Uri.https(host, path, query);

  /// The API host in use, resolved by racing the config endpoint over
  /// [_hosts]; every later call reuses the winner. Concurrent callers share
  /// one race.
  Future<String> _host() => _hostFuture ??= _resolveHost();

  Future<String> _resolveHost() async {
    final winner = await raceFirst<({String host, StripchatConfig config})>(
      [for (final host in _hosts) StripchatApi.configUrl(host)],
      (url, cancel) async {
        final response = await _get(url, cancel: cancel);
        // A bad body fails this host's lane; another host may still answer.
        final config = StripchatApi.config(response.text, status: response.status);
        return (host: url.host, config: config);
      },
      timeout: const Duration(seconds: 20),
    );
    if (winner == null) {
      // Every mirror failed the race (blocked config endpoint, a captive
      // network). The canonical host still serves the API, so keep it and
      // carry on with an empty config: directory and room entry work, only
      // the CDN fallback list and the danmaku socket are lost.
      _cachedConfig = const StripchatConfig(hlsStreamHosts: {}, websocketUrl: '', websocketToken: '');
      return StripchatApi.apiHost;
    }
    _cachedConfig = winner.config;
    return winner.host;
  }

  /// The raw config, resolved with the active host on the first call and
  /// cached after.
  StripchatConfig? _cachedConfig;

  /// The raw config body (no CDN probe), from the active host's config race.
  Future<StripchatConfig> _rawConfig() async {
    final cached = _cachedConfig;
    if (cached != null) return cached;
    await _host();
    return _cachedConfig!;
  }

  // Catalog -------------------------------------------------------------------

  @override
  Future<List<LiveCategory>> getCategories(int page, int pageSize) async {
    if (page != 1) return const [];
    return StripchatApi.catalog();
  }

  // Directory -----------------------------------------------------------------

  /// Query parameters by catalogue area id. Ids use the platform's own tag
  /// names; the legacy ids are kept so areas followed before the catalogue
  /// split still resolve. `primaryTag` defaults to girls.
  static const Map<String, Map<String, String>> _areaQuery = {
    'girls': {'primaryTag': 'girls'},
    'all': {'primaryTag': 'girls'},
    'men': {'primaryTag': 'men'},
    'trans': {'primaryTag': 'trans'},
    'couples': {'primaryTag': 'couples'},
    'recommended': {'filterGroupTags': '[["recommended"]]'},
    'mobile': {'filterGroupTags': '[["mobile"]]'},
    'tagLanguageChinese': {'filterGroupTags': '[["tagLanguageChinese"]]'},
    'chinese': {'filterGroupTags': '[["tagLanguageChinese"]]'},
    'tagLanguageJapanese': {'filterGroupTags': '[["tagLanguageJapanese"]]'},
    'japanese': {'filterGroupTags': '[["tagLanguageJapanese"]]'},
    'tagLanguageKorean': {'filterGroupTags': '[["tagLanguageKorean"]]'},
    'korean': {'filterGroupTags': '[["tagLanguageKorean"]]'},
    'tagLanguageRussianSpeaking': {'filterGroupTags': '[["tagLanguageRussianSpeaking"]]'},
    'russian': {'filterGroupTags': '[["tagLanguageRussianSpeaking"]]'},
    'asmr': {'filterGroupTags': '[["asmr"]]'},
    'doCosplay': {'filterGroupTags': '[["doCosplay"]]'},
    'cosplay': {'filterGroupTags': '[["doCosplay"]]'},
    'ageTeen': {'filterGroupTags': '[["ageTeen"]]'},
    'teen': {'filterGroupTags': '[["ageTeen"]]'},
    'doPublicPlace': {'filterGroupTags': '[["doPublicPlace"]]'},
    'outdoor': {'filterGroupTags': '[["doPublicPlace"]]'},
    'autoTagNew': {'filterGroupTags': '[["autoTagNew"]]'},
    'new': {'filterGroupTags': '[["autoTagNew"]]'},
    'autoTagInteractiveToy': {'filterGroupTags': '[["autoTagInteractiveToy"]]'},
    'interactive': {'filterGroupTags': '[["autoTagInteractiveToy"]]'},
  };

  /// Page [page] of models sorted by [area].
  @override
  Future<LiveDirectoryPage> getDirectoryPage({int page = 1, LiveArea? category, CancelToken? cancel}) async {
    final number = page < 1 ? 1 : page;
    final extra = _areaQuery[_areaId(category)] ?? const {'primaryTag': 'girls'};
    const limit = StripchatApi.pageSize;
    final offset = (number - 1) * limit;
    final host = await _host();
    final response = await _get(
      _api(host, '/api/front/models', {
        'limit': '$limit',
        'offset': '$offset',
        'primaryTag': extra['primaryTag'] ?? 'girls',
        'filterGroupTags': ?extra['filterGroupTags'],
      }),
      cancel: cancel,
    );
    final models = StripchatApi.modelsList(response.text, status: response.status);
    final rooms = <String, LiveRoom>{};
    for (final m in models) {
      final isLive = m.isLive && StripchatApi.isLiveStatus(m.status);
      rooms[m.username.toLowerCase()] = _card(m, isLive: isLive);
    }
    final hasMore = StripchatApi.hasRecommendedModels(response.text, status: response.status);
    return LiveDirectoryPage(rooms: rooms.values, page: number, hasMore: hasMore);
  }

  static String _areaId(LiveArea? area) {
    if (area == null) return 'girls';
    return area.platform == _site ? area.areaId.trim() : 'girls';
  }

  /// Live models by viewers (recommendations).
  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async {
    final limit = pageSize.clamp(1, StripchatApi.pageSize);
    final offset = (page - 1) * limit;
    final host = await _host();
    final response = await _get(
      _api(host, '/api/front/models', {
        'limit': '$limit',
        'primaryTag': 'girls',
        'filterGroupTags': '[["tagLanguageChinese"]]',
        'offset': '$offset',
      }),
    );
    final models = StripchatApi.modelsList(response.text, status: response.status);
    return [for (final m in models) _card(m, isLive: m.isLive && StripchatApi.isLiveStatus(m.status))];
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    final result = await getDirectoryPage(page: page, category: category);
    return result.rooms.toList();
  }

  // Search --------------------------------------------------------------------

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) async =>
      searchRoomsCancellable(keyword, page: page, pageSize: pageSize);

  /// Search models matching [keyword], live and offline; [pageSize] is
  /// sent, limited to 1-60. A blank keyword gives nothing without a request.
  @override
  Future<List<LiveRoom>> searchRoomsCancellable(
    String keyword, {
    int page = 1,
    int pageSize = 30,
    CancelToken? cancel,
  }) async {
    final text = keyword.trim();
    if (text.isEmpty) return const [];
    final limit = pageSize.clamp(1, StripchatApi.pageSize);
    final offset = (page - 1) * limit;
    final host = await _host();
    final response = await _get(
      _api(host, '/api/front/v4/models/search/suggestion', {
        'query': text.length > StripchatApi.maxKeywordLength ? text.substring(0, StripchatApi.maxKeywordLength) : text,
        'primaryTag': 'girls',
        'limit': '$limit',
        'offset': '$offset',
      }),
      cancel: cancel,
    );
    final models = StripchatApi.searchModels(response.text, status: response.status);
    return [for (final m in models) _card(m, isLive: m.isLive && StripchatApi.isLiveStatus(m.status))];
  }

  // Rooms ---------------------------------------------------------------------

  /// Resolve [username] to its numeric id via `/api/front/users/user-ids/<username>`.
  Future<int> _resolveModelId(String username) async {
    final host = await _host();
    final response = await _get(_api(host, '/api/front/users/user-ids/$username'));
    if (response.status == 404) throw NotFound(_site, 'user-ids: no id for "$username"');
    final root = _checked(response.text, status: response.status, what: 'user-ids');
    final id = jsonInt(root['id']);
    if (id == null || id <= 0) throw NotFound(_site, 'user-ids: no id for "$username"');
    return id;
  }

  /// Get the cam detail (stream info and card fields).
  Future<StripchatCam> _getCam(int modelId) async {
    final host = await _host();
    final response = await _get(
      _api(host, '/api/front/v2/models/$modelId/cam', {
        'timezoneOffset': '-480',
        'triggerRequest': 'loadCam',
        'withRecentShow': '1',
      }),
    );
    return StripchatApi.camDetail(response.text, modelId: modelId, status: response.status);
  }

  /// The room with its stream (when live).
  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) async {
    final parsed = StripchatApi.parseRoomId(roomId);
    final username = parsed.username;
    if (!StripchatApi.isUsername(username)) throw NotFound(_site, 'room id "$username" is not a valid username');
    final modelId = parsed.userId ?? await _resolveModelId(username);
    final cam = await _getCam(modelId);
    final isLive = cam.isLive && StripchatApi.isLiveStatus(cam.status);
    LiveRoom room = _card(cam.toModel(), isLive: isLive);
    if (!isLive) return room;
    // Override introduction/notice from cam fields.
    room = room.copyWith(
      introduction: cam.introduction.isEmpty ? null : cam.introduction,
      notice: cam.notice.isEmpty ? null : cam.notice,
    );
    // Fetch member total when live.
    final host = await _host();
    final membersResponse = await _get(_api(host, '/api/front/v2/models/$modelId/members'));
    final members = StripchatApi.members(membersResponse.text, status: membersResponse.status);
    if (members != null) {
      room = room.copyWith(
        onlineViewers: members.total > 0 ? '${members.total}' : null,
        audienceMetricType: members.total > 0 ? AudienceMetricType.onlineViewers : null,
      );
    }
    // Build the HLS master URIs: probe each edge-hls CDN in parallel
    // (`StripchatApi.probed`), keep the response times on the config, fall
    // back to the common CDN list for the misses, and order the quality
    // lines fastest-first (`StripchatApi.masterUris`).
    // A config race that fails costs the CDN fallbacks and the danmaku socket,
    // not the room: the platform's own lines below still play it.
    StripchatConfig probedConfig;
    try {
      probedConfig = await _probedConfig();
    } on Object {
      probedConfig = const StripchatConfig(hlsStreamHosts: {}, websocketUrl: '', websocketToken: '');
    }
    // The cam answer carries the playlists the platform itself hands out
    // (`hlsLines`); the CDN hosts below are only the fallback, for the usual
    // case where the platform names none.
    final direct = StripchatApi.directUris(cam.hlsLines);
    final masters = StripchatApi.masterUris(cam.streamName, probedConfig);
    final uris = <Uri>[];
    for (final uri in [...direct, ...masters]) {
      if (!uris.contains(uri)) uris.add(uri);
    }
    if (uris.isEmpty) return room;
    // Qualities and variants are resolved on demand in `getPlayQualities`
    // and `resolvePlayUrlsRaw`, which fetch every master in parallel rather
    // than one at a time.
    return room.copyWith(
      data: StripchatRoomData(
        modelId: cam.modelId,
        username: cam.username,
        streamName: cam.streamName,
        master: uris.first,
        masterUris: uris,
        isLive: true,
        apiHost: host,
        hlsLines: direct,
      ),
      danmakuData: StripchatDanmakuArgs(
        websocketUrl: probedConfig.websocketUrl,
        token: probedConfig.websocketToken,
        modelId: cam.modelId,
        apiHost: host,
      ),
    );
  }

  /// Follow-card refresh: the cam card, no stream check.
  @override
  Future<LiveRoom> getRoomDetailForRefresh({required String roomId}) async {
    final parsed = StripchatApi.parseRoomId(roomId);
    final username = parsed.username;
    if (!StripchatApi.isUsername(username)) throw NotFound(_site, 'room id "$username" is not a valid username');
    final modelId = parsed.userId ?? await _resolveModelId(username);
    final cam = await _getCam(modelId);
    final isLive = cam.isLive && StripchatApi.isLiveStatus(cam.status);
    LiveRoom room = _card(cam.toModel(), isLive: isLive);
    if (cam.introduction.isNotEmpty) room = room.copyWith(introduction: cam.introduction);
    if (cam.notice.isNotEmpty) room = room.copyWith(notice: cam.notice);
    return room;
  }

  /// Batch follow-card refresh: every requested room's status in one
  /// `/api/front/guests/watch-history` call per batch of up to 60 ids, the
  /// batches run in parallel. Rooms the answer does not confirm are left for
  /// the caller to refresh individually.
  @override
  Future<Map<String, LiveRoom>> refreshFollowBatch(List<LiveRoom> rooms) async {
    final byId = <int, LiveRoom>{};
    for (final room in rooms) {
      final parsed = StripchatApi.parseRoomId(room.roomId);
      final id = parsed.userId ?? int.tryParse(room.userId ?? '');
      if (id != null && id > 0 && !byId.containsKey(id)) byId[id] = room;
    }
    if (byId.length < 2) return const {};
    final host = await _host();
    final batches = StripchatApi.watchHistoryBatches(byId.keys.toList());
    final confirmed = <String, LiveRoom>{};
    await Future.wait(
      batches.map((ids) async {
        final response = await _get(StripchatApi.watchHistoryUrl(host, ids));
        for (final m in StripchatApi.modelsWatchHistory(response.text, status: response.status)) {
          final room = byId[m.modelId];
          if (room == null) continue;
          confirmed[room.identityKey] = _card(m, isLive: m.isLive && StripchatApi.isLiveStatus(m.status));
        }
      }),
    );
    return confirmed;
  }

  /// The probed config (CDN hosts with measured response times), resolved
  /// once and shared by every later room entry.
  Future<StripchatConfig> _probedConfig() => _probedFuture ??= _probeOnce();

  Future<StripchatConfig> _probeOnce() async {
    final config = await _rawConfig();
    return StripchatApi.probed(http, config);
  }

  /// Recording: detail with stream, same as room entry.
  @override
  Future<LiveRoom> getRoomDetailForRecording({required String roomId}) => getRoomDetail(roomId: roomId);

  /// Whether the room is live.
  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    final room = await getRoomDetailForRefresh(roomId: roomId);
    return room.isLiveNow;
  }

  // Streams -------------------------------------------------------------------

  /// Fetch every CDN master in parallel and return the per-CDN variant lists.
  /// Each host's variants are kept separate (one list per [data.masterUris]
  /// entry) so a height tier can collect its line from every CDN that has
  /// one. A host that fails contributes an empty list, it does not drag the
  /// others down.
  Future<List<List<StripchatVariant>>> _allVariants(StripchatRoomData data) async {
    Future<List<StripchatVariant>> fetch(Uri master) async {
      try {
        final r = await _get(master);
        return StripchatApi.parseVariants(r.text, master: master, status: r.status);
      } catch (_) {
        // A CDN that fails leaves no line for that host.
        return const <StripchatVariant>[];
      }
    }

    return await Future.wait([for (final m in data.masterUris) fetch(m)]);
  }

  /// The platform's own playlists (the room data's `hlsLines`) as lines, for
  /// a source that plays without a master to split into heights.
  static List<LivePlayLine> _straightLines(StripchatRoomData data) => [
    for (final (i, uri) in data.hlsLines.indexed)
      LivePlayLine(
        uri.toString(),
        headers: {
          'user-agent': StripchatApi.headers['user-agent']!,
          'origin': 'https://${data.apiHost}',
          'referer': 'https://${data.apiHost}/${data.username}/',
        },
        format: StreamFormat.hls,
        lineId: '${data.streamName}-hls$i',
      ),
  ];

  /// One line per answering CDN for a quality's [height] (the [LivePlayLine]
  /// of each [data.masterUris] host that offers that height, in master order,
  /// which is fastest-CDN order from the config probe).
  static List<LivePlayLine> _linesFor(int height, List<List<StripchatVariant>> allVariants, StripchatRoomData data) {
    final lines = <LivePlayLine>[];
    var i = 0;
    for (final variants in allVariants) {
      for (final v in variants) {
        if (v.height != height) continue;
        lines.add(
          LivePlayLine(
            v.url,
            headers: {
              'user-agent': StripchatApi.headers['user-agent']!,
              'origin': 'https://${data.apiHost}',
              'referer': 'https://${data.apiHost}/${data.username}/',
            },
            format: StreamFormat.hls,
            codec: v.codec,
            lineId: '${data.streamName}-cdn$i',
          ),
        );
        break;
      }
      i++;
    }
    return lines;
  }

  /// Build the quality tiers from the per-CDN variant lists: one tier per
  /// distinct height, ordered from the highest to the lowest. Each tier's
  /// [LivePlayQuality.data] carries the [List<LivePlayLine>] of that height
  /// across every CDN that answers, so the playback-line fetch reads it
  /// instead of requesting the masters again.
  static List<LivePlayQuality> _qualitiesFrom(List<List<StripchatVariant>> allVariants, StripchatRoomData data) {
    final byHeight = <int, List<LivePlayLine>>{};
    for (final list in allVariants) {
      for (final v in list) {
        if (v.height <= 0) continue;
        byHeight
            .putIfAbsent(v.height, () => <LivePlayLine>[])
            .add(
              LivePlayLine(
                v.url,
                headers: {
                  'user-agent': StripchatApi.headers['user-agent']!,
                  'origin': 'https://${data.apiHost}',
                  'referer': 'https://${data.apiHost}/${data.username}/',
                },
                format: StreamFormat.hls,
                codec: v.codec,
                lineId: '${data.streamName}-cdn${byHeight[v.height]!.length}',
              ),
            );
      }
    }
    final tiers = byHeight.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      for (final height in tiers)
        LivePlayQuality(
          quality: '${height}p',
          id: '$height',
          data: List<LivePlayLine>.unmodifiable(byHeight[height]!),
          sort: height * 10000000,
        ),
    ];
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualities({required LiveRoom detail}) async {
    final data = detail.data as StripchatRoomData?;
    if (data == null) throw const StreamUnavailable(_site, 'no stream data');
    if (data.masterUris.isEmpty) throw const StreamUnavailable(_site, 'no master uri');
    // Fetch every CDN master in true parallel; the tier list below carries
    // each height's lines, so this is the only request for the masters.
    final allVariants = await _allVariants(data);
    if (allVariants.every((list) => list.isEmpty)) {
      // A platform line can be a media playlist rather than a master: nothing
      // to split into heights, yet it plays as it is.
      final straight = _straightLines(data);
      if (straight.isEmpty) throw const StreamUnavailable(_site, 'no variant');
      return [LivePlayQuality(quality: 'auto', id: 'auto', data: straight)];
    }
    return _qualitiesFrom(allVariants, data);
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async =>
      (await resolvePlayUrlsRaw(detail: detail, quality: quality)).urls;

  @override
  Future<LivePlayUrlResolution> resolvePlayUrlsRaw({required LiveRoom detail, required LivePlayQuality quality}) async {
    final lines = quality.data is List<LivePlayLine> ? quality.data as List<LivePlayLine> : const <LivePlayLine>[];
    if (lines.isEmpty) throw const StreamUnavailable(_site, 'quality carries no lines');
    // No master request: the tiers already hold this height's CDN lines.
    return LivePlayUrlResolution.lines(lines, appliedQualityData: quality.selectionId);
  }

  @override
  Future<LivePlayUrlResolution> resolvePlayUrlsForRecoveryRaw({
    required LiveRoom detail,
    required LivePlayQuality quality,
  }) async {
    // Recovery re-reads the masters so a CDN whose answer had gone stale gets
    // a fresh one; the result is re-attached to the tiers that follow.
    final data = detail.data as StripchatRoomData?;
    if (data == null) throw const StreamUnavailable(_site, 'no stream data');
    if (data.masterUris.isEmpty) throw const StreamUnavailable(_site, 'no master uri');
    final allVariants = await _allVariants(data);
    final height = quality.id is int ? quality.id as int : int.tryParse('${quality.id}') ?? 0;
    if (height <= 0) throw StreamUnavailable(_site, 'invalid quality id $quality.id');
    final lines = _linesFor(height, allVariants, data);
    if (lines.isEmpty) throw StreamUnavailable(_site, 'no url for quality $quality.id');
    return LivePlayUrlResolution.lines(lines, appliedQualityData: quality.selectionId);
  }

  // Helpers -------------------------------------------------------------------

  static LiveRoom _card(StripchatModel m, {required bool isLive}) {
    final section = _sectionFor(m);
    final area = section == null
        ? null
        : LiveArea(
            platform: _site,
            areaType: section.id,
            typeName: section.name,
            areaId: section.id,
            areaName: '全部${section.name}',
          );
    final viewers = m.viewersCount > 0 ? '${m.viewersCount}' : '';
    return LiveRoom(
      roomId: '${m.username}?uid=${m.modelId}',
      userId: '${m.modelId}',
      platform: _site,
      title: m.title,
      nick: m.username,
      avatar: m.avatarUrl,
      cover: m.popularSnapshotTimestamp > 0
          ? StripchatApi.thumbnailUrl(m.popularSnapshotTimestamp, '${m.modelId}')
          : '',
      area: section?.name ?? '',
      areaId: section?.id,
      areaReference: area,
      watching: '',
      // `viewersCount` and the members totals are viewers in the room right
      // now, not a cumulative session total.
      onlineViewers: viewers,
      followers: m.favoritedCount > 0 ? '${m.favoritedCount}' : '0',
      audienceMetricType: viewers.isEmpty ? AudienceMetricType.unknown : AudienceMetricType.onlineViewers,
      liveStatus: isLive ? LiveStatus.live : LiveStatus.offline,
      startedAt: m.startedAt,
      introduction: m.description.isEmpty ? null : m.description,
      restriction: StripchatApi.restrictionFor(m.status),
      link: StripchatApi.roomPageUrl(m.username),
    );
  }

  /// The platform section a model belongs to. A female group show is the
  /// couples section; a male group show stays in men's. The cam answer often
  /// omits `genderGroup`, so `gender` is the fallback.
  static ({String id, String name})? _sectionFor(StripchatModel m) {
    final group = m.genderGroup.trim().toUpperCase();
    final gender = m.gender.trim().toLowerCase();
    final broadcast = m.broadcastGender.trim().toLowerCase();
    if (group == 'T' || gender == 'tranny') return (id: 'trans', name: '变性');
    if (group == 'M' || gender == 'male' || gender == 'males') return (id: 'men', name: '男生');
    if (group == 'C' || broadcast == 'couple' || broadcast == 'couples') {
      return (id: 'couples', name: '情侣');
    }
    if (group == 'F' || gender == 'female' || gender == 'females') {
      return broadcast == 'group' ? (id: 'couples', name: '情侣') : (id: 'girls', name: '女生');
    }
    return null;
  }

  /// Resolves a URL to a room id.
  @override
  String? roomIdFromUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !StripchatApi.isApiHost(uri.host)) return null;
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    final username = segments.first;
    if (!StripchatApi.isUsername(username)) return null;
    // Keep the numeric id from links that carry one, so room entry can skip
    // the extra user-ids request.
    final uid = int.tryParse(uri.queryParameters['uid'] ?? '');
    return uid != null && uid > 0 ? '$username?uid=$uid' : username;
  }
}

Map<String, dynamic> _checked(String body, {required String what, int status = 200}) {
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
