import 'dart:async';
import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';

const String _site = RoyalApi.site;

/// What a room needs to play: the master playlist the page handed out.
final class RoyalRoomData {
  /// Creates the data.
  const new({required this.slug, required this.master});

  /// The room's slug.
  final String slug;

  /// The HLS master playlist.
  final Uri master;
}

/// The RoyalCams adapter (royalcamslive.com, the BongaCams white label).
///
/// Anonymous and read-only; the public chat is a socket of the platform's
/// own chat service (`packages/live_danmaku`'s royal connection joins it).
/// Room ids are page slugs, case-insensitive on the platform's side (a
/// page's stream is `stream_<SLUG>` in capitals).
///
/// - Catalog: the site's own catalogue paths (girls and its tags, couples),
///   one area each.
/// - Lists: server-rendered model cards, 60 a page, `?p=<page>`.
/// - Search: the performer search page, one page of cards.
/// - Room entry: the site's own `getRoomData` (`POST /tools/amf.php`, no page
///   read), whose `localData` names the edge and its video server and whose
///   `performerData` gives the online state, the status and the picture; the
///   master is `<videoServerUrl>/hls/stream_<slug>/playlist.m3u8`, and its
///   variants are read on demand.
final class RoyalSite extends LiveSite
    with LiveSiteLinks
    implements LiveSiteDirectoryPager, LiveCancellableSearch, LivePlayUrlResolver, LiveSiteRoomRefresher {
  /// Creates the adapter.
  new(this.http);

  /// Transport.
  final LiveHttp http;

  @override
  String get id => _site;

  @override
  String get name => 'ROYAL直播';

  // Requests ------------------------------------------------------------------

  Future<LiveResponse> _get(Uri url, {CancelToken? cancel, Map<String, String>? headers}) async {
    try {
      return await http.send(LiveRequest(site: _site, url: url, headers: headers ?? RoyalApi.headers, cancel: cancel));
    } on TransportFailure catch (failure) {
      if (failure.reason == TransportReason.cancelled) rethrow;
      throw NetworkFailure(_site, failure.toString());
    }
  }

  Future<String> _page(Uri url, {CancelToken? cancel}) async {
    final response = await _get(url, cancel: cancel);
    if (response.status == 404) throw NotFound(_site, 'no page at $url');
    if (response.status < 200 || response.status >= 400) {
      throw NetworkFailure(_site, 'HTTP ${response.status} for $url');
    }
    return response.text;
  }

  // Catalog -------------------------------------------------------------------

  /// The site's catalogue: girls with the tags the site itself lists, and
  /// couples.
  static const List<({String path, String name})> areas = [
    (path: 'girls', name: '全部'),
    (path: 'girls/teen', name: '青年'),
    (path: 'girls/mature', name: '熟女'),
    (path: 'girls/milf', name: 'MILF'),
    (path: 'girls/asian', name: '亚洲'),
    (path: 'girls/latina', name: '拉丁'),
    (path: 'girls/ebony', name: '黑人'),
    (path: 'girls/indian', name: '印度'),
    (path: 'girls/big-tits', name: '大胸'),
    (path: 'girls/huge-tits', name: '超大'),
    (path: 'girls/blonde', name: '金发'),
    (path: 'girls/brunette', name: '棕发'),
    (path: 'girls/redhead', name: '红发'),
    (path: 'girls/lesbian', name: '女同'),
    (path: 'girls/ukrainian', name: '乌克兰'),
    (path: 'couples', name: '情侣'),
  ];

  LiveArea _area(({String path, String name}) area) =>
      LiveArea(platform: _site, areaType: 'girls', typeName: '女孩', areaId: area.path, areaName: area.name);

  @override
  Future<List<LiveCategory>> getCategories(int page, int pageSize) async {
    if (page != 1) return const [];
    return [
      LiveCategory(
        id: 'girls',
        name: '女孩',
        children: [
          for (final area in areas)
            if (area.path == 'girls' || area.path.startsWith('girls/')) _area(area),
        ],
      ),
      LiveCategory(
        id: 'couples',
        name: '情侣',
        children: [
          for (final area in areas)
            if (area.path == 'couples') _area(area),
        ],
      ),
    ];
  }

  // Directory -----------------------------------------------------------------

  static String _path(LiveArea? area) {
    if (area == null || area.platform != _site) return 'girls';
    final path = area.areaId.trim();
    return areas.any((entry) => entry.path == path) ? path : 'girls';
  }

  @override
  Future<LiveDirectoryPage> getDirectoryPage({int page = 1, LiveArea? category, CancelToken? cancel}) async {
    final number = page < 1 ? 1 : page;
    final html = await _page(RoyalApi.listUrl(_path(category), number), cancel: cancel);
    final cards = RoyalApi.cards(html);
    return LiveDirectoryPage(
      rooms: [for (final card in cards) _room(card, area: category)],
      page: number,
      hasMore: RoyalApi.hasNextPage(html, cards),
    );
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async =>
      (await getDirectoryPage(page: page, category: category)).rooms.toList();

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async =>
      (await getDirectoryPage(page: page)).rooms.toList();

  static LiveRoom _room(RoyalCard card, {LiveArea? area}) => LiveRoom(
    roomId: card.slug,
    platform: _site,
    nick: card.name,
    avatar: card.avatar,
    cover: card.avatar,
    area: area?.areaName ?? '',
    areaId: area?.areaId,
    areaReference: area,
    liveStatus: card.isLive ? LiveStatus.live : LiveStatus.offline,
    link: RoyalApi.webPageUrl(card.slug).toString(),
  );

  // Search --------------------------------------------------------------------

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) =>
      searchRoomsCancellable(keyword, page: page, pageSize: pageSize);

  /// The performer search page: one page of cards, no paging.
  @override
  Future<List<LiveRoom>> searchRoomsCancellable(
    String keyword, {
    int page = 1,
    int pageSize = 30,
    CancelToken? cancel,
  }) async {
    final text = keyword.trim();
    if (text.isEmpty || page > 1) return const [];
    final html = await _page(RoyalApi.searchUrl(text), cancel: cancel);
    return [for (final card in RoyalApi.cards(html)) _room(card)];
  }

  // Room ----------------------------------------------------------------------

  @override
  Future<LiveRoom> getRoomDetail({required String roomId}) => _detail(roomId, withTags: true);

  @override
  Future<LiveRoom> getRoomDetailForRefresh({required String roomId}) => _detail(roomId);

  @override
  Future<bool> getLiveStatus({required String roomId}) async => (await _detail(roomId)).isLiveNow;

  Future<LiveRoom> _detail(String roomId, {bool withTags = false}) async {
    final slug = roomId.trim();
    if (!RoyalApi.isSlug(slug)) throw NotFound(_site, 'room id "$roomId" is not a valid slug');
    // The room data answer is the whole room: online state, status, picture,
    // the edge and its video server. No page has to be read for it.
    final room = RoyalApi.room(await _roomData(slug));
    if (room == null) throw NotFound(_site, 'no room data for "$slug"');
    final master = room.master;
    // A private or group show is live but has no public stream to hand out.
    final watchable = room.isLive && !room.isPrivate;
    final playable = watchable && master != null;
    // The tags come from the chat data, which `getRoomData` does not carry;
    // they are decoration, so a room detail is still given without them.
    final tags = withTags ? await _tags(room.slug) : const <String>[];
    return LiveRoom(
      roomId: room.slug,
      platform: _site,
      title: room.name,
      nick: room.name,
      avatar: room.avatar,
      // A live room's card is the stream itself, taken from its own edge.
      cover: switch ((watchable, room.vsid)) {
        (true, final int vsid) => RoyalApi.snapshotUrl(vsid, room.slug, DateTime.now()).toString(),
        _ => room.avatar,
      },
      liveStatus: playable ? LiveStatus.live : LiveStatus.offline,
      restriction: room.isPrivate ? LiveRestriction.private : LiveRestriction.none,
      // The chat header's interests, as the site lists them.
      area: tags.isEmpty ? '' : tags.join(' · '),
      link: RoyalApi.webPageUrl(room.slug).toString(),
      data: playable ? RoyalRoomData(slug: room.slug, master: master) : null,
      // The chat backend never confirms a join to an offline room, so only a
      // live one hands its danmaku arguments out.
      danmakuData: watchable ? RoyalDanmakuArgs(slug: room.slug) : null,
    );
  }

  /// The `getRoomData` answer of [slug]'s room, decoded.
  Future<Object?> _roomData(String slug) async {
    final LiveResponse response;
    try {
      response = await http.send(
        LiveRequest(
          site: _site,
          url: RoyalApi.roomDataUrl(DateTime.now()),
          method: 'POST',
          headers: RoyalApi.roomDataHeaders(slug),
          body: utf8.encode(RoyalApi.roomDataBody(slug)),
          timeout: const Duration(seconds: 8),
        ),
      );
    } on TransportFailure catch (failure) {
      throw NetworkFailure(_site, failure.toString());
    }
    if (response.status == 404) throw NotFound(_site, 'no room "$slug"');
    if (response.status < 200 || response.status >= 300) {
      throw NetworkFailure(_site, 'HTTP ${response.status} for room "$slug"');
    }
    try {
      return response.json;
    } on FormatException catch (error) {
      throw NotFound(_site, 'room data of "$slug": ${error.message}');
    }
  }

  /// The room's tags from its chat data, or none: the request is decoration
  /// and never fails the room.
  Future<List<String>> _tags(String slug) async {
    try {
      final response = await http.send(
        LiveRequest(
          site: _site,
          url: RoyalApi.chatDataUrl(slug),
          headers: RoyalApi.chatDataHeaders(slug),
          timeout: const Duration(seconds: 8),
        ),
      );
      if (response.status < 200 || response.status >= 300) return const [];
      return RoyalApi.tags(response.json);
    } on Object {
      return const [];
    }
  }

  // Streams -------------------------------------------------------------------

  @override
  Future<List<LivePlayQuality>> getPlayQualities({required LiveRoom detail}) async {
    final data = detail.data as RoyalRoomData?;
    if (data == null) throw const StreamUnavailable(_site, 'no stream data');
    final master = await _master(data);
    final variants = master.isEmpty ? const <RoyalVariant>[] : RoyalApi.variants(master, source: data.master);
    final lines = [
      for (final variant in variants)
        LivePlayLine(
          variant.url,
          headers: RoyalApi.mediaHeaders(data.slug),
          format: StreamFormat.hls,
          width: variant.width,
          height: variant.height,
        ),
    ];
    if (lines.isEmpty) {
      // A media playlist instead of a master, or one this build cannot read:
      // it still plays as it is.
      return [
        LivePlayQuality(
          quality: 'auto',
          id: 'auto',
          data: [
            LivePlayLine(data.master.toString(), headers: RoyalApi.mediaHeaders(data.slug), format: StreamFormat.hls),
          ],
        ),
      ];
    }
    return [
      for (final line in lines)
        LivePlayQuality(
          quality: line.height == null ? '自动' : '${line.height}p',
          id: line.url,
          sort: (line.height ?? 0) * 10000000,
          data: [line],
        ),
    ];
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async =>
      (await resolvePlayUrlsRaw(detail: detail, quality: quality)).urls;

  @override
  Future<LivePlayUrlResolution> resolvePlayUrlsRaw({required LiveRoom detail, required LivePlayQuality quality}) async {
    final lines = quality.data is List<LivePlayLine> ? quality.data! as List<LivePlayLine> : const <LivePlayLine>[];
    if (lines.isEmpty) throw const StreamUnavailable(_site, 'quality carries no lines');
    return LivePlayUrlResolution.lines(lines, appliedQualityData: quality.selectionId);
  }

  /// The master playlist text; empty when the CDN refuses it (the page's own
  /// address still plays).
  Future<String> _master(RoyalRoomData data) async {
    try {
      final response = await _get(data.master, headers: RoyalApi.mediaHeaders(data.slug));
      if (response.status < 200 || response.status >= 400) return '';
      return response.text;
    } on SiteError {
      return '';
    }
  }

  // Links ---------------------------------------------------------------------

  @override
  String? roomIdFromUrl(String url) => RoyalApi.slugFromUrl(url);
}
