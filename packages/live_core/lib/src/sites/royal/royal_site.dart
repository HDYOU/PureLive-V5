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
/// - Lists: the site's own `tools/listing_v3.php` (JSON, 72 a page,
///   `offset`/`limit`), filtered by a curated category or by one interest;
///   every card carries its concurrent viewers. The same endpoint answers a
///   batch of rooms by name (`h=`, ten at a time), which refreshes a follow
///   list in one request per ten instead of one per room.
/// - Search: the performer search page, one page of cards.
/// - Room entry: the site's own `getRoomData` (`POST /tools/amf.php`, no page
///   read), whose `localData` names the edge and its video server and whose
///   `performerData` gives the online state, the status and the picture; the
///   master is `<videoServerUrl>/hls/stream_<slug>/playlist.m3u8`, and its
///   variants are read on demand.
final class RoyalSite extends LiveSite
    with LiveSiteLinks
    implements
        LiveSiteDirectoryPager,
        LiveCancellableSearch,
        LivePlayUrlResolver,
        LiveSiteRoomRefresher,
        LiveSiteFollowBatchRefresher,
        LiveSiteFollowBatchPolicy {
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

  /// The site's catalogue: the female tab's curated categories, and couples.
  ///
  /// A category is not an interest: the site filters a listing by one or the
  /// other, and a value it does not know is silently dropped (the whole tab
  /// comes back), so every code here was checked against the site's own
  /// counts. `乌克兰` is the exception the other way round — the site knows it
  /// as an interest, not a category.
  static const List<({String id, String name, String tab, String? category, String? tag})> areas = [
    (id: 'all', name: '全部', tab: 'female', category: null, tag: null),
    (id: 'teen', name: '青年', tab: 'female', category: 'teens-18', tag: null),
    (id: 'mature', name: '熟女', tab: 'female', category: 'mature', tag: null),
    (id: 'asian', name: '亚洲', tab: 'female', category: 'asian', tag: null),
    (id: 'latina', name: '拉丁', tab: 'female', category: 'latina', tag: null),
    (id: 'ebony', name: '黑人', tab: 'female', category: 'ebony', tag: null),
    (id: 'indian', name: '印度', tab: 'female', category: 'indian', tag: null),
    (id: 'big-tits', name: '大胸', tab: 'female', category: 'big-tits', tag: null),
    (id: 'huge-tits', name: '超大', tab: 'female', category: 'huge-tits', tag: null),
    (id: 'blonde', name: '金发', tab: 'female', category: 'blonde', tag: null),
    (id: 'brunette', name: '棕发', tab: 'female', category: 'brunette', tag: null),
    (id: 'redhead', name: '红发', tab: 'female', category: 'redhead', tag: null),
    (id: 'lesbian', name: '女同', tab: 'female', category: 'lesbian', tag: null),
    (id: 'ukrainian', name: '乌克兰', tab: 'female', category: null, tag: 'ukrainian'),
    (id: 'couples', name: '情侣', tab: 'couples', category: null, tag: null),
  ];

  /// The Chinese name of a tag, by the code the site gives it (`dancing`,
  /// `anal-play`): the site labels a tag in English only, so its own text is
  /// not what the app shows. A code not listed keeps the site's text.
  static const Map<String, String> tagNames = {
    'anal-play': '肛交',
    'ass-fucking': '后庭',
    'blowjob': '口交',
    'camshow': '摄像头秀',
    'chatting': '聊天',
    'cock-sucking': '吮吸',
    'cumming': '高潮',
    'cunnilingus': '舔阴',
    'dancing': '跳舞',
    'deepthroat': '深喉',
    'dildo-play': '假阳具',
    'dildofucking': '假阳具插',
    'dildoing': '假阳具自慰',
    'dreaming': '睡梦',
    'enjoying': '享受',
    'feet-fuck': '足交',
    'female-domination': '女支配',
    'fingering': '指交',
    'fisting': '拳交',
    'flashing': '露出',
    'foot-fetish': '足恋',
    'fucking': '性交',
    'fucking-hard': '猛干',
    'girl-on-girl': '女女',
    'group-sex': '群交',
    'handjob': '手活',
    'hd-plus': '高清频道',
    'jerking': '撸动',
    'kissing': '接吻',
    'licking': '舔',
    'love-making': '做爱',
    'lovense': '玩具互动',
    'massage': '按摩',
    'masturbation': '自慰',
    'mobile-live': '手机直播',
    'new-teens': '新少女',
    'no-fucking': '不插入',
    'pussyrubbing': '摩擦',
    'recordable': '可录制',
    'rubbing': '蹭',
    'smoking': '抽烟',
    'squirt': '潮吹',
    'stripping': '脱衣',
    'striptease': '脱衣秀',
    'sucking': '吸吮',
    'teasing': '挑逗',
    'toys': '玩具',
  };

  /// The name of tag [code] in Chinese: its own, or the site's text as it
  /// came (a tag nobody translated yet still names a room).
  static String tagName(String code, {String fallback = ''}) =>
      tagNames[code] ?? (fallback.isEmpty ? code : fallback);

  /// The site's interests (its `tags`) that carry a picture of their own, and
  /// so can stand as an area with artwork: `anal-play`, `dancing`, `squirt`.
  ///
  /// The catalogue's categories have no picture at all (their list is words
  /// and an icon sprite), while these have a 16-pixel icon at
  /// `images/tags/default/<code>/16/2x/img.webp` — every code here was checked
  /// against that CDN and answers, and its listing is not empty (the counts in
  /// the site's own answers run from hundreds to over a thousand rooms). The
  /// names come from [tagNames].
  static const List<String> interestCodes = [
    'anal-play',
    'camshow',
    'chatting',
    'cumming',
    'dancing',
    'dildo-play',
    'dildofucking',
    'dildoing',
    'dreaming',
    'enjoying',
    'feet-fuck',
    'female-domination',
    'fingering',
    'fisting',
    'flashing',
    'foot-fetish',
    'fucking',
    'fucking-hard',
    'handjob',
    'kissing',
    'licking',
    'lovense',
    'massage',
    'masturbation',
    'no-fucking',
    'pussyrubbing',
    'squirt',
    'stripping',
    'sucking',
  ];

  /// The area of a catalogue entry: its id keeps the entry, the listing is
  /// built from it.
  LiveArea _area(({String id, String name, String tab, String? category, String? tag}) area, {String picture = ''}) =>
      LiveArea(
        platform: _site,
        areaType: 'catalog',
        // The catalogue's tab is the room's kind, and the app names both in
        // Chinese.
        typeName: area.tab == 'couples' ? '情侣' : '女孩',
        areaId: area.id,
        areaName: area.name,
        areaPic: picture,
      );

  @override
  Future<List<LiveCategory>> getCategories(int page, int pageSize) async {
    if (page != 1) return const [];
    final pictures = await Future.wait([for (final area in areas) _cover(area)]);
    final byId = {for (final (index, area) in areas.indexed) area.id: pictures[index]};
    LiveArea area(({String id, String name, String tab, String? category, String? tag}) entry) =>
        _area(entry, picture: byId[entry.id] ?? '');
    return [
      LiveCategory(
        id: 'girls',
        name: '女孩',
        children: [
          for (final entry in areas)
            if (entry.tab == 'female') area(entry),
        ],
      ),
      LiveCategory(
        id: 'couples',
        name: '情侣',
        children: [
          for (final entry in areas)
            if (entry.tab == 'couples') area(entry),
        ],
      ),
      // The interests that have a picture: the catalogue's own areas have
      // none, so these are the ones that show artwork in the area list.
      LiveCategory(
        id: 'interests',
        name: '兴趣',
        children: [
          for (final code in interestCodes)
            LiveArea(
              platform: _site,
              areaType: 'tag',
              typeName: '兴趣',
              areaId: 'female/$code',
              areaName: tagName(code),
              areaPic: RoyalApi.tagIconUrl(code.replaceAll('-', '_')),
            ),
        ],
      ),
    ];
  }

  /// The picture a catalogue entry shows in the app's area list: the site's
  /// own icon of the interest, and nothing else.
  ///
  /// Only some interests have one (a 16-pixel icon), and a catalogue category
  /// has no picture of its own; an entry without an icon is left blank and the
  /// app draws its own artwork. Nothing is borrowed from a room: a room's
  /// cover changes as rooms come and go, which is not a category's picture.
  Future<String> _cover(({String id, String name, String tab, String? category, String? tag}) area) =>
      _tagIcon(area.tag ?? area.category ?? '');

  /// The site's own icon of the interest [code], or '' when it has none: the
  /// answer is a picture or a 404, so the entry is asked once. The site spells
  /// an interest's icon with underscores (`anal_play` for `anal-play`).
  Future<String> _tagIcon(String code) async {
    final plain = code.trim();
    if (plain.isEmpty) return '';
    for (final variant in {plain, plain.replaceAll('-', '_')}) {
      final url = Uri.parse(RoyalApi.tagIconUrl(variant));
      try {
        final response = await _get(url, headers: {'user-agent': RoyalApi.userAgent});
        if (response.status >= 200 && response.status < 300) return url.toString();
      } on Object {
        continue;
      }
    }
    return '';
  }

  // Directory -----------------------------------------------------------------

  /// How many rooms a page of a listing carries (the site's own page size).
  static const int tagPageSize = 72;

  @override
  Future<LiveDirectoryPage> getDirectoryPage({int page = 1, LiveArea? category, CancelToken? cancel}) async {
    final number = page < 1 ? 1 : page;
    final target = _target(category);
    return await _listingPage(target, number, area: category ?? _area(areas.first), cancel: cancel);
  }

  /// What a listing asks for: the tab and its one filter.
  static ({String tab, String? category, String? tag}) _target(LiveArea? area) {
    if (area == null || area.platform != _site) return (tab: 'female', category: null, tag: null);
    if (area.areaType == 'tag') {
      // A room's own tag: `female/dancing`.
      final parts = area.areaId.split('/');
      if (parts.length == 2 && parts.every((part) => part.trim().isNotEmpty)) {
        return (tab: parts.first, category: null, tag: parts.last);
      }
      return (tab: 'female', category: null, tag: null);
    }
    for (final entry in areas) {
      if (entry.id == area.areaId) return (tab: entry.tab, category: entry.category, tag: entry.tag);
    }
    return (tab: 'female', category: null, tag: null);
  }

  /// One page of a listing: `tools/listing_v3.php` answers JSON with the
  /// cards, their concurrent viewers and the tab's total room count, so the
  /// end of the list is known instead of guessed.
  Future<LiveDirectoryPage> _listingPage(
    ({String tab, String? category, String? tag}) target,
    int number, {
    required LiveArea area,
    CancelToken? cancel,
  }) async {
    final offset = (number - 1) * tagPageSize;
    final response = await _get(
      RoyalApi.listingUrl(
        tab: target.tab,
        offset: offset,
        limit: tagPageSize,
        category: target.category,
        tag: target.tag,
      ),
      cancel: cancel,
      headers: RoyalApi.listingHeaders(tab: target.tab, tag: target.tag),
    );
    if (response.status < 200 || response.status >= 300) {
      throw NetworkFailure(_site, 'HTTP ${response.status} for the ${area.areaName} listing');
    }
    final listing = RoyalApi.listing(response.json);
    if (listing == null) throw NotFound(_site, 'no listing for "${area.areaName}"');
    return LiveDirectoryPage(
      rooms: [for (final card in listing.cards) _room(card, area: area)],
      page: number,
      hasMore: listing.cards.isNotEmpty && offset + listing.cards.length < listing.total,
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
    watching: card.viewers?.toString() ?? '',
    audienceMetricType: card.viewers == null ? AudienceMetricType.unknown : AudienceMetricType.onlineViewers,
    link: RoyalApi.webPageUrl(card.slug).toString(),
  );

  // Search --------------------------------------------------------------------

  // Batch ---------------------------------------------------------------------

  /// Ten rooms a request is the site's own cap; a longer list is split.
  @override
  int? get maxFollowBatchSize => RoyalApi.batchLimit;

  /// Refreshes [rooms] from the site's own batch answer (`h=`): one request
  /// per ten rooms, each answering the room's name, picture, edge, concurrent
  /// viewers and whether it still streams.
  @override
  Future<Map<String, LiveRoom>> refreshFollowBatch(List<LiveRoom> rooms) async {
    final bySlug = <String, LiveRoom>{};
    for (final room in rooms) {
      if (room.platform != _site) continue;
      final slug = room.roomId.trim();
      if (!RoyalApi.isSlug(slug)) continue;
      bySlug.putIfAbsent(slug.toLowerCase(), () => room);
    }
    if (bySlug.isEmpty) return const {};
    final confirmed = <String, LiveRoom>{};
    // The rooms are asked for by the spelling the app has kept, not by the
    // key the answer is matched on.
    final slugs = [for (final room in bySlug.values) room.roomId.trim()];
    for (var start = 0; start < slugs.length; start += RoyalApi.batchLimit) {
      final chunk = slugs.sublist(start, (start + RoyalApi.batchLimit).clamp(0, slugs.length));
      final response = await _get(
        RoyalApi.batchUrl(chunk),
        headers: RoyalApi.listingHeaders(tab: 'female'),
      );
      if (response.status < 200 || response.status >= 300) continue;
      final listing = RoyalApi.listing(response.json);
      if (listing == null) continue;
      for (final card in listing.cards) {
        final room = bySlug[card.slug.toLowerCase()];
        if (room == null) continue;
        confirmed[room.identityKey] = _room(card, area: room.areaReference);
      }
    }
    return confirmed;
  }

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
  Future<LiveRoom> getRoomDetail({required String roomId}) => _detail(roomId);

  @override
  Future<LiveRoom> getRoomDetailForRefresh({required String roomId}) => _detail(roomId);

  @override
  Future<bool> getLiveStatus({required String roomId}) async => (await _detail(roomId)).isLiveNow;

  Future<LiveRoom> _detail(String roomId) async {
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
    // The tags and the performer's flag and age come from the chat data,
    // which `getRoomData` does not carry; they are decoration, so a room
    // detail is still given without them. A refresh asks for them too: the
    // title it rebuilds would otherwise lose the flag and the age.
    final chat = await _chat(room.slug);
    final tag = chat.tag;
    return LiveRoom(
      roomId: room.slug,
      platform: _site,
      title: _title(room.name, chat.profile),
      nick: room.name,
      avatar: room.avatar,
      // A live room's card is the stream itself, taken from its own edge.
      cover: switch ((watchable, room.vsid)) {
        (true, final int vsid) => RoyalApi.snapshotUrl(vsid, room.slug, DateTime.now()).toString(),
        _ => room.avatar,
      },
      liveStatus: playable ? LiveStatus.live : LiveStatus.offline,
      restriction: room.isPrivate ? LiveRestriction.private : LiveRestriction.none,
      // The chat header's first interest names the room, and its tag lists
      // the rooms of the same interest.
      area: tag == null ? '' : tagName(tag.code, fallback: tag.name),
      areaId: tag?.areaId,
      areaReference: switch (tag) {
        final RoyalTag tag => LiveArea(
          platform: _site,
          areaType: 'tag',
          typeName: '标签',
          areaId: tag.areaId,
          areaName: tagName(tag.code, fallback: tag.name),
          // Only some interests have a picture, and it is a 16-pixel icon of
          // the tag; a tag without one is left as the app draws it.
          areaPic: tag.icon,
        ),
        _ => null,
      },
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

  /// The room's own tag and its performer's profile from its chat data, both
  /// empty when the answer is missing: the request is decoration and never
  /// fails the room.
  Future<({RoyalTag? tag, RoyalProfile? profile})> _chat(String slug) async {
    try {
      final response = await http.send(
        LiveRequest(
          site: _site,
          url: RoyalApi.chatDataUrl(slug),
          headers: RoyalApi.chatDataHeaders(slug),
          timeout: const Duration(seconds: 8),
        ),
      );
      if (response.status < 200 || response.status >= 300) return (tag: null, profile: null);
      return (tag: RoyalApi.tag(response.json), profile: RoyalApi.profile(response.json));
    } on Object {
      return (tag: null, profile: null);
    }
  }

  /// The title the room shows: the site's flag and the performer's age around
  /// the name (`🇬🇧 MaddieBryggs 24岁`), each left out when the profile has it
  /// not.
  static String _title(String name, RoyalProfile? profile) {
    final flag = profile?.flag ?? '';
    final age = profile?.age;
    return [
      if (flag.isNotEmpty) flag,
      name,
      if (age != null) '$age岁',
    ].join(' ');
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
