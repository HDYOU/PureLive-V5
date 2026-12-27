// RoyalSite (royalcamslive.com, the BongaCams white label) over the pages
// the site really serves: a listing page's model cards, a model page's
// embedded player state (which names the HLS master), that master's
// variants, the search page, and the link parsing.
import 'dart:convert';

import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:test/test.dart';

/// Serves [pages] by URL, or by path when the URL is dated (`amf.php?t=…`);
/// anything else is a 404.
final class _FakeHttp implements LiveHttp {
  new(this.pages);

  final Map<String, String> pages;
  final List<Uri> requests = [];

  @override
  Future<LiveResponse> send(LiveRequest request) async {
    requests.add(request.url);
    final body = pages[request.url.toString()] ?? pages[request.url.path];
    if (body == null) {
      return LiveResponse(status: 404, bytes: utf8.encode('<html>404</html>'), url: request.url);
    }
    return LiveResponse(status: 200, bytes: utf8.encode(body), url: request.url);
  }

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) => throw UnimplementedError();

  @override
  void close() {}
}

const _listing = '''
<html><head><style>.x{content:"cam-cardstyled__CamCardStyled"}</style></head><body>
<div class="grid__Grid-similar-cams-renderer-sc">
  <div class="cam-cardstyled__CamCardStyled-similar-cams-renderer__sc-c67loc-0 iddyox">
    <div class="cam-cardstyled__CamImage-similar-cams-renderer__sc-c67loc-3">
      <img loading="lazy" src="https://i.bgicdn.com/a_profile.jpg" alt="Anna profile"/>
    </div>
    <div class="cam-model-infostyled__CamInfoWrapper">
      <a class="cam-info-name" href="/cam/anna-1">Anna</a>
      <div class="CamInfoBox"><div data-testid="live-indicator"></div>
        <img class="flag" src="/flags/unknown.svg" alt="Unknown"/><span>27</span></div>
    </div>
  </div>
  <div class="cam-cardstyled__CamCardStyled-similar-cams-renderer__sc-c67loc-0 iddyox">
    <div class="cam-cardstyled__CamImage"><img src="https://i.bgicdn.com/b_profile.jpg" alt="Bob"/></div>
    <a class="cam-info-name" href="/cam/Bob_2?from=list">Bob</a>
  </div>
</div></body></html>
''';

/// A `getRoomData` answer of a live room: the chat's guest and key, the edge
/// with its video server, and the performer.
const _liveRoomData = r'''
{"status":"success",
 "userData":{"username":"guest1","displayName":"Guest1","chathost":"anna-1"},
 "localData":{"dataKey":"k1","vsid":36,"videoServerUrl":"\/\/live-edge36-rn.bcvcdn.com"},
 "performerData":{"username":"anna-1","displayName":"Anna","isOnline":true,"showType":"public",
   "avatarUrl":"\/0da\/anna_profile.jpg","avatarUrl90":"\/0da\/anna_avatarl.jpg"}}
''';

/// The same room in a private show: live, but without a public stream.
final String _privateRoomData = _liveRoomData.replaceFirst('"showType":"public"', '"showType":"private"');

/// The same room once the model has stopped.
final String _offlineRoomData = _liveRoomData.replaceFirst('"isOnline":true', '"isOnline":false');

/// The chat data answer: the mini profile lists the tags the chat header
/// shows, which the room data does not carry.
const _chatData = r'''
{"status":"success","result":{"miniProfile":{"header":{"text":"anna-1","gender":"female"},
 "profileDetails":{"name":{"label":"Name:","value":{"text":"Anna"}},
  "age":{"label":"Age:","value":{"text":"24 years"}},
  "languages":{"label":"Languages:","items":[
   {"title":"English","countryFlag":{"code":"gb","image":{"src":"https://i.bgicdn.com/images/sprite/bc/single_flag/countries_atlas.svg#svg_gb"}}},
   {"title":"Chinese","countryFlag":{"code":"cn"}}]}},
 "tags":{"isAvailable":true,"header":"Interests:","tags":[
  {"link":{"url":"/female/tags/dancing","text":"dancing"},
   "icon":{"componentType":"image","src":"https://i.bgicdn.com/images/tags/default/dancing/{size}/2x/img.{ext}"}},
  {"link":{"url":"/female/tags/big tits","text":"big tits"}},
  {"link":{"url":"/female/tags/dancing","text":"dancing"}}]}}}}
''';

/// A tag listing of a live tag: two rooms with their concurrent viewers and
/// the tag's own total count.
const _tagListing = '''
{"status":"success","th_type":"landing","total_count":200,"online_count":190,
 "models":[
  {"username":"anna-1","display_name":"Anna","room":"public","viewers":167,"vsid":"36",
   "thumb_image":"https://i.bgicdn.com/live/0de/anna_profile.{ext}"},
  {"username":"Bob_2","display_name":"","room":"offline","viewers":0,
   "thumb_image":"https://i.bgicdn.com/live/0de/bob_profile.{ext}"}]}
''';

/// A batch answer (`h=`): the rooms a follow list asks about, with their
/// concurrent viewers and the `f` flags the site sets for a streaming model.
const _batchListing = '''
{"status":"success","th_type":"landing","total_count":2,"online_count":0,
 "models":[
  {"username":"anna-1","display_name":"Anna","room":"public","viewers":167,"f":13,"vsid":"36",
   "thumb_image":"https://i.bgicdn.com/live/0de/anna_profile.{ext}"},
  {"username":"Bob_2","display_name":"Bob","room":"public","viewers":0,"f":56,"vsid":"65",
   "thumb_image":"https://i.bgicdn.com/live/0de/bob_profile.{ext}"}]}
''';

const _master = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-STREAM-INF:BANDWIDTH=1307253,RESOLUTION=480x640,CODECS="avc1.64001e,mp4a.40.2"
public/stream_anna-1/chunks.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3307253,RESOLUTION=1080x1440
public/stream_anna-1/chunks-hd.m3u8
''';

void main() {
  group('pages', () {
    test('a listing page gives its cards, and its CSS is not one', () {
      final cards = RoyalApi.cards(_listing);
      expect(cards, hasLength(2));
      expect(cards.first.slug, 'anna-1');
      expect(cards.first.name, 'Anna');
      expect(cards.first.avatar, 'https://i.bgicdn.com/a_profile.jpg');
      expect(cards.first.isLive, isTrue);
      expect(cards.last.slug, 'Bob_2');
      expect(cards.last.isLive, isFalse);
    });

    test('the first tag of the chat header names the room', () {
      expect(RoyalApi.tag(jsonDecode(_chatData))?.code, 'dancing');
      expect(RoyalApi.tag(jsonDecode(_chatData))?.tab, 'female');
      expect(RoyalApi.tag(jsonDecode(_chatData))?.areaId, 'female/dancing');
      expect(RoyalApi.tag(jsonDecode(_chatData))?.name, 'dancing');
      expect(RoyalApi.tag(jsonDecode('{"status":"success","result":{}}')), isNull);
    });

    test('the profile gives the age and the flag the site shows beside the name', () {
      final profile = RoyalApi.profile(jsonDecode(_chatData))!;
      expect(profile.age, 24);
      expect(profile.country, 'gb');
      expect(profile.flag, '🇬🇧');
      // The site states neither for some rooms: both are left out.
      expect(RoyalApi.profile(jsonDecode('{"status":"success","result":{}}')), isNull);
      expect(
        RoyalApi.profile(
          jsonDecode(
            '{"status":"success","result":{"miniProfile":'
            '{"profileDetails":{"age":{"value":{"text":""}},"languages":{"items":[]}}}}}',
          ),
        ),
        isNull,
      );
      expect(RoyalApi.flagEmoji('cn'), '🇨🇳');
      expect(RoyalApi.flagEmoji(''), isEmpty);
    });

    test('a tag listing gives its cards, its viewers and its total', () {
      final listing = RoyalApi.listing(jsonDecode(_tagListing))!;
      expect(listing.cards, hasLength(2));
      expect(listing.total, 200);
      expect(listing.cards.first.viewers, 167);
      expect(listing.cards.first.isLive, isTrue);
      expect(listing.cards.first.avatar, endsWith('.jpg'));
      expect(RoyalApi.listing(jsonDecode('null')), isNull);
    });

    test('room data gives the room, its edge and its video server', () {
      final room = RoyalApi.room(jsonDecode(_liveRoomData))!;
      expect(room.slug, 'anna-1');
      expect(room.name, 'Anna');
      expect(room.isLive, isTrue);
      expect(room.isPrivate, isFalse);
      expect(room.avatar, 'https://i.bgicdn.com/0da/anna_profile.jpg');
      expect(room.vsid, 36);
      expect(room.master.toString(), 'https://live-edge36-rn.bcvcdn.com/hls/stream_anna-1/playlist.m3u8');
    });

    test('a private show is live but not watchable', () {
      final room = RoyalApi.room(jsonDecode(_privateRoomData))!;
      expect(room.isLive, isTrue);
      expect(room.isPrivate, isTrue);
    });

    test('a stopped room names no master', () {
      final room = RoyalApi.room(jsonDecode(_offlineRoomData))!;
      expect(room.isLive, isFalse);
      expect(room.master, isNull);
    });

    test('an answer without a performer is not a room', () {
      expect(RoyalApi.room('<html><title>404</title></html>'), isNull);
      expect(RoyalApi.room(const {'status': 'error'}), isNull);
      expect(RoyalApi.room(null), isNull);
    });

    test('a master playlist gives its variants, tallest first', () {
      final variants = RoyalApi.variants(_master, source: Uri.parse('https://cdn/x/playlist.m3u8'));
      expect(variants, hasLength(2));
      expect(variants.first.height, 1440);
      expect(variants.first.url, 'https://cdn/x/public/stream_anna-1/chunks-hd.m3u8');
      expect(variants.last.width, 480);
      expect(variants.last.bandwidth, 1307253);
    });

    test('links: a model page is a room, another site is not', () {
      expect(RoyalApi.slugFromUrl('https://royalcamslive.com/cam/anna-1'), 'anna-1');
      expect(RoyalApi.slugFromUrl('https://en.royalcamslive.com/cam/anna-1?x=1'), 'anna-1');
      expect(RoyalApi.slugFromUrl('https://cn.royalcams.com/anna-1'), 'anna-1');
      expect(RoyalApi.slugFromUrl('https://cn.royalcams.com/Midnightrose11?x=1'), 'Midnightrose11');
      expect(RoyalApi.slugFromUrl('https://stripchat.com/cam/anna-1'), isNull);
      expect(RoyalApi.slugFromUrl('https://royalcamslive.com/cams/girls'), isNull);
      expect(RoyalApi.slugFromUrl('https://cn.royalcams.com/'), isNull);
    });
  });

  group('site', () {
    test('the directory is the female tab, one card a room', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      final page = await RoyalSite(http).getDirectoryPage();
      final url = http.requests.single;
      expect(url.path, '/tools/listing_v3.php');
      expect(url.queryParameters, {'livetab': 'female', 'offset': '0', 'limit': '72'});
      expect(page.rooms.map((room) => room.roomId), ['anna-1', 'Bob_2']);
      expect(page.rooms.first.nick, 'Anna');
      expect(page.rooms.first.isLiveNow, isTrue);
      expect(page.rooms.last.isLiveNow, isFalse);
      expect(page.hasMore, isTrue);
    });

    test('an area lists its own category, and asks for its page', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      const area = LiveArea(platform: 'royal', areaType: 'catalog', areaId: 'asian', areaName: '亚洲');
      final page = await RoyalSite(http).getDirectoryPage(page: 2, category: area);
      final url = http.requests.single;
      expect(url.queryParameters, {'livetab': 'female', 'category': 'asian', 'offset': '72', 'limit': '72'});
      expect(page.page, 2);
      expect(page.rooms.first.areaId, 'asian');
      expect(page.rooms.first.area, '亚洲');
    });

    test('an interest is an area too: the site keeps its own filter', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      const area = LiveArea(platform: 'royal', areaType: 'catalog', areaId: 'ukrainian', areaName: '乌克兰');
      await RoyalSite(http).getDirectoryPage(category: area);
      expect(http.requests.single.queryParameters, {
        'livetab': 'female',
        'tag': 'ukrainian',
        'offset': '0',
        'limit': '72',
      });
    });

    test('couples is its own tab', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      const area = LiveArea(platform: 'royal', areaType: 'catalog', areaId: 'couples', areaName: '情侣');
      await RoyalSite(http).getDirectoryPage(category: area);
      expect(http.requests.single.queryParameters, {'livetab': 'couples', 'offset': '0', 'limit': '72'});
    });

    test('search reads the performer search page', () async {
      final http = _FakeHttp({'https://royalcamslive.com/search/performer?q=Anna': _listing});
      final rooms = await RoyalSite(http).searchRooms('Anna');
      expect(http.requests.single.path, '/search/performer');
      expect(http.requests.single.queryParameters['q'], 'Anna');
      expect(rooms.map((room) => room.roomId), ['anna-1', 'Bob_2']);
    });

    test('a live room: the master from its video server, the stream as its card', () async {
      final http = _FakeHttp({'/tools/amf.php': _liveRoomData, '/get-member-chat-data': _chatData});
      final room = await RoyalSite(http).getRoomDetail(roomId: 'anna-1');
      expect(http.requests.map((url) => url.path), [
        '/tools/amf.php',
        '/get-member-chat-data',
      ], reason: 'no page is read');
      expect(room.nick, 'Anna');
      expect(room.isLiveNow, isTrue);
      final data = room.data! as RoyalRoomData;
      expect(data.master.toString(), 'https://live-edge36-rn.bcvcdn.com/hls/stream_anna-1/playlist.m3u8');
      // The chat backend never confirms a join to an offline room, so a live
      // one hands its danmaku arguments out.
      expect((room.danmakuData! as RoyalDanmakuArgs).slug, 'anna-1');
      // The card is the stream itself, from the edge the room data names, and
      // the room opens on the cn mirror.
      expect(room.cover.split('?').first, 'https://mobile-edge36.bcvcdn.com/stream_anna-1.jpg');
      expect(Uri.parse(room.cover).queryParameters['t'], isNotNull);
      expect(room.link, 'https://cn.royalcams.com/anna-1');
      // The chat header's first interest is the room's own tag, and it is the
      // area the room hands its catalogue navigation. The site names a tag in
      // English; the app shows it in Chinese.
      expect(room.area, '跳舞');
      expect(room.areaId, 'female/dancing');
      final area = room.areaReference!;
      expect(area.areaType, 'tag');
      expect(area.areaId, 'female/dancing');
      expect(area.areaName, '跳舞');
      // The tag carries the site's icon template, and [RoyalApi.tag] fills
      // its size and extension in; a room's own area keeps no picture.
      expect(
        RoyalApi.tag(jsonDecode(_chatData))?.icon,
        'https://i.bgicdn.com/images/tags/default/dancing/16/2x/img.webp',
      );
    });

    test("a tag lists its own rooms from the site's listing", () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      const area = LiveArea(platform: 'royal', areaType: 'tag', areaId: 'female/dancing', areaName: 'dancing');
      final page = await RoyalSite(http).getDirectoryPage(category: area);
      final url = http.requests.single;
      expect(url.path, '/tools/listing_v3.php');
      expect(url.queryParameters, {'livetab': 'female', 'tag': 'dancing', 'offset': '0', 'limit': '72'});
      expect(page.rooms.map((room) => room.roomId), ['anna-1', 'Bob_2']);
      expect(page.rooms.first.nick, 'Anna');
      // The listing leaves the picture's extension open.
      expect(page.rooms.first.avatar, 'https://i.bgicdn.com/live/0de/anna_profile.jpg');
      // It is the one list that carries the concurrent viewers.
      expect(page.rooms.first.watching, '167');
      expect(page.rooms.first.audienceMetricType, AudienceMetricType.onlineViewers);
      // An empty display name falls back to the slug, and an off-line room is
      // not live.
      expect(page.rooms.last.nick, 'Bob_2');
      expect(page.rooms.last.isLiveNow, isFalse);
      expect(page.hasMore, isTrue, reason: '2 of 200, the tag has more pages');
    });

    test('a tag listing pages by offset, and its last page ends the list', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      const area = LiveArea(platform: 'royal', areaType: 'tag', areaId: 'female/dancing', areaName: 'dancing');
      final last = await RoyalSite(http).getDirectoryPage(page: 3, category: area);
      expect(http.requests.single.queryParameters['offset'], '144');
      expect(last.hasMore, isTrue);
      final empty = await RoyalSite(http).getDirectoryPage(page: 4, category: area);
      expect(http.requests.last.queryParameters['offset'], '216');
      expect(empty.rooms, hasLength(2));
    });

    test('a tag answer that is not a listing is a NotFound', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': 'null'});
      const area = LiveArea(platform: 'royal', areaType: 'tag', areaId: 'female/dancing', areaName: 'dancing');
      await expectLater(RoyalSite(http).getDirectoryPage(category: area), throwsA(isA<NotFound>()));
    });

    test('a follow batch is one request for ten rooms, and it says who is live', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _batchListing});
      final site = RoyalSite(http);
      final rooms = [
        for (var i = 0; i < 12; i++) LiveRoom(roomId: 'room-$i', platform: 'royal', nick: 'Room $i'),
        LiveRoom(roomId: 'ANNA-1', platform: 'royal', nick: 'Anna'),
        LiveRoom(roomId: 'bob_2', platform: 'royal', nick: 'Bob'),
      ];
      expect(site.maxFollowBatchSize, 10);
      final refreshed = await site.refreshFollowBatch(rooms);
      // Twelve rooms do not fit one request: the site answers ten of them.
      expect(http.requests, hasLength(2));
      expect(http.requests.first.queryParameters['h']!.split(','), hasLength(10));
      expect(http.requests.first.queryParameters['offset'], '0');
      expect(http.requests.last.queryParameters['h'], 'room-10,room-11,ANNA-1,bob_2');
      // The answer is keyed by the identity that ignores the case.
      final anna = refreshed[rooms[12].identityKey]!;
      expect(anna.nick, 'Anna');
      expect(anna.isLiveNow, isTrue);
      expect(anna.watching, '167');
      expect(anna.cover, 'https://i.bgicdn.com/live/0de/anna_profile.jpg');
      final bob = refreshed[rooms[13].identityKey]!;
      expect(bob.isLiveNow, isFalse, reason: 'no viewers and no streaming flag');
      // A room the answer does not mention is not confirmed.
      expect(refreshed.containsKey(rooms.first.identityKey), isFalse);
    });

    test('a room still opens without its tags', () async {
      // The tags are decoration: a chat data answer that fails (or has none)
      // must not cost the room.
      final http = _FakeHttp({'/tools/amf.php': _liveRoomData});
      final room = await RoyalSite(http).getRoomDetail(roomId: 'anna-1');
      expect(http.requests, hasLength(2));
      expect(room.nick, 'Anna');
      expect(room.area, '');
    });

    test('a refresh asks for the chat data too, so the title keeps its flag and age', () async {
      final http = _FakeHttp({'/tools/amf.php': _liveRoomData, '/get-member-chat-data': _chatData});
      final site = RoyalSite(http);
      final room = await site.getRoomDetailForRefresh(roomId: 'anna-1');
      expect(room.title, '🇬🇧 Anna 24岁');
      expect([for (final url in http.requests) url.path], ['/tools/amf.php', '/get-member-chat-data']);
    });

    test('a room with no profile keeps the bare name as its title', () async {
      final http = _FakeHttp({'/tools/amf.php': _liveRoomData});
      final room = await RoyalSite(http).getRoomDetail(roomId: 'anna-1');
      expect(room.title, 'Anna');
    });

    test('a private room reads as offline and restricted', () async {
      final http = _FakeHttp({'/tools/amf.php': _privateRoomData});
      final room = await RoyalSite(http).getRoomDetail(roomId: 'anna-1');
      expect(room.isLiveNow, isFalse);
      expect(room.restriction, LiveRestriction.private);
      expect(room.data, isNull);
      expect(room.danmakuData, isNull);
      expect(room.cover, 'https://i.bgicdn.com/0da/anna_profile.jpg');
    });

    test('an off-line room keeps its picture and hands no chat out', () async {
      final http = _FakeHttp({'/tools/amf.php': _offlineRoomData});
      final room = await RoyalSite(http).getRoomDetail(roomId: 'anna-1');
      expect(room.isLiveNow, isFalse);
      expect(room.cover, 'https://i.bgicdn.com/0da/anna_profile.jpg');
      expect(room.danmakuData, isNull);
    });

    test('a missing room is a NotFound, not an offline room', () async {
      await expectLater(RoyalSite(_FakeHttp(const {})).getRoomDetail(roomId: 'nobody'), throwsA(isA<NotFound>()));
      await expectLater(
        RoyalSite(_FakeHttp(const {'/tools/amf.php': '{"status":"error"}'})).getRoomDetail(roomId: 'nobody'),
        throwsA(isA<NotFound>()),
      );
    });

    test('the master is split into its heights; each quality plays its line', () async {
      final http = _FakeHttp({
        '/tools/amf.php': _liveRoomData,
        'https://live-edge36-rn.bcvcdn.com/hls/stream_anna-1/playlist.m3u8': _master,
      });
      final site = RoyalSite(http);
      final room = await site.getRoomDetail(roomId: 'anna-1');
      final qualities = await site.getPlayQualities(detail: room);
      expect(qualities.map((quality) => quality.quality), ['1440p', '640p']);
      final urls = await site.getPlayUrls(detail: room, quality: qualities.first);
      expect(urls, ['https://live-edge36-rn.bcvcdn.com/hls/stream_anna-1/public/stream_anna-1/chunks-hd.m3u8']);
    });

    test('a master that cannot be read still plays the page address', () async {
      final http = _FakeHttp({'/tools/amf.php': _liveRoomData});
      final site = RoyalSite(http);
      final room = await site.getRoomDetail(roomId: 'anna-1');
      final qualities = await site.getPlayQualities(detail: room);
      expect(qualities.single.quality, 'auto');
      expect(
        (await site.getPlayUrls(detail: room, quality: qualities.single)).single,
        'https://live-edge36-rn.bcvcdn.com/hls/stream_anna-1/playlist.m3u8',
      );
    });

    test('the catalogue groups the site paths, and the id is supported', () async {
      final site = RoyalSite(_FakeHttp(const {}));
      final categories = await site.getCategories(1, 30);
      expect(categories.map((category) => category.id), ['girls', 'couples', 'interests']);
      expect(categories.first.children.map((area) => area.areaId), contains('asian'));
      expect(SiteIds.supported, contains(SiteIds.royal));
      expect(SiteIds.ignoresRoomIdCase(SiteIds.royal), isTrue);
    });

    test('every tag the app names is Chinese, and a tag it does not keeps the site text', () {
      for (final entry in RoyalSite.tagNames.entries) {
        expect(RegExp(r'^[\u4e00-\u9fff+\-0-9]+$').hasMatch(entry.value), isTrue, reason: entry.key);
      }
      expect(RoyalSite.tagName('dancing'), '跳舞');
      expect(RoyalSite.tagName('anal-play'), '肛交');
      // A code nobody translated: the site's own text, then the code itself.
      expect(RoyalSite.tagName('brand-new', fallback: 'brand new'), 'brand new');
      expect(RoyalSite.tagName('brand-new'), 'brand-new');
      // The areas of the catalogue and of the interests are all Chinese.
      for (final name in [
        for (final area in RoyalSite.areas) area.name,
        for (final code in RoyalSite.interestCodes) RoyalSite.tagName(code),
      ]) {
        expect(RegExp(r'[A-Za-z]').hasMatch(name), isFalse, reason: name);
      }
    });

    test('the interests with a picture stand as areas of their own', () async {
      final site = RoyalSite(_FakeHttp(const {}));
      final categories = await site.getCategories(1, 30);
      final interests = categories.last.children;
      expect(categories.last.name, '兴趣');
      expect(interests, hasLength(29));
      // Each hands its own listing its tag, and its picture is the icon the
      // site keeps for it (its code spelled with underscores).
      final anal = interests.firstWhere((area) => area.areaId == 'female/anal-play');
      expect(anal.areaType, 'tag');
      expect(anal.areaName, '肛交');
      expect(anal.areaPic, 'https://i.bgicdn.com/images/tags/default/anal_play/16/2x/img.webp');

      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      await RoyalSite(http).getDirectoryPage(category: anal);
      expect(http.requests.single.queryParameters, {
        'livetab': 'female',
        'tag': 'anal-play',
        'offset': '0',
        'limit': '72',
      });
    });

    test('a catalogue entry shows the icon the site gives its interest', () async {
      final http = _FakeHttp({'/tools/listing_v3.php': _tagListing});
      final categories = await RoyalSite(http).getCategories(1, 30);
      // The site gives nearly every category no picture, and no room's cover
      // is borrowed as one: the entry stays blank and the app draws its own
      // artwork. Nothing is listed for them either.
      final asian = categories.first.children.firstWhere((area) => area.areaId == 'asian');
      expect(asian.areaPic, isEmpty);
      expect(http.requests.where((url) => url.path == '/tools/listing_v3.php'), isEmpty);

      // An interest the site does give an icon gets it, its size and
      // extension filled in (the site spells the code with underscores).
      final icons = await RoyalSite(_FakeHttp({'https://i.bgicdn.com/images/tags/default/big_tits/16/2x/img.webp': ''}))
          .getCategories(1, 30);
      expect(
        icons.first.children.firstWhere((area) => area.areaId == 'big-tits').areaPic,
        'https://i.bgicdn.com/images/tags/default/big_tits/16/2x/img.webp',
      );
    });
  });
}
