import 'dart:convert';

import 'package:live_core/src/html.dart';
import 'package:meta/meta.dart';

const _site = 'royal';

/// One model card of a RoyalCams listing page.
@immutable
final class RoyalCard {
  /// Creates the card.
  const new({required this.slug, required this.name, required this.avatar, required this.isLive, this.viewers});

  /// The model's page slug (`/cam/<slug>`), the room id.
  final String slug;

  /// The name the page shows.
  final String name;

  /// The profile picture, or empty.
  final String avatar;

  /// Whether the card carries the live indicator.
  final bool isLive;

  /// Concurrent viewers the listing reports (the tag listing does), or null.
  final int? viewers;
}

/// The performer's age and country, as the site's profile states them.
@immutable
final class RoyalProfile {
  /// Creates the profile.
  const new({this.age, this.country = ''});

  /// The age in years, null when the profile states none.
  final int? age;

  /// The two-letter code of the flag the site shows, empty when it shows none.
  final String country;

  /// The flag as an emoji, empty when the profile has none.
  String get flag => RoyalApi.flagEmoji(country);
}

/// A tag of the site's chat header: the code its listing takes and the label
/// it shows.
@immutable
final class RoyalTag {
  /// Creates the tag.
  const new({required this.tab, required this.code, required this.name, this.icon = ''});

  /// The tab the tag belongs to (`female`, `couples`): its listing is that
  /// tab's.
  final String tab;

  /// The tag's own code (`dancing`), the `tag` of its listing.
  final String code;

  /// The label the site shows.
  final String name;

  /// The tag's own icon, in the site's template form
  /// (`…/images/tags/default/dancing/{size}/2x/img.{ext}`), or empty for a
  /// tag the site gives no picture: only some tags have one. Its only size
  /// is 16 (32 at 2x), so it is an icon, not artwork.
  final String icon;

  /// The room's area: a tag libels a room, and its own list keeps the tab.
  String get areaId => '$tab/$code';
}

/// One page of a tag's rooms from `tools/listing_v3.php`.
@immutable
final class RoyalListing {
  /// Creates the page.
  const new({required this.cards, required this.total});

  /// The rooms of the page, in the site's order.
  final List<RoyalCard> cards;

  /// How many rooms the tag has in all.
  final int total;
}

/// The model a RoyalCams room page describes.
@immutable
final class RoyalRoom {
  /// Creates the room.
  const new({
    required this.slug,
    required this.name,
    required this.isLive,
    required this.status,
    required this.avatar,
    this.vsid,
    this.master,
  });

  /// The room's own slug, the room id.
  final String slug;

  /// The name the page shows.
  final String name;

  /// Whether the model is broadcasting (`isOnline` in the room data).
  final bool isLive;

  /// The platform's own status word (`public`, `private`, `group`...).
  final String status;

  /// The profile picture, or empty.
  final String avatar;

  /// The edge number the room's master and its live snapshot come from.
  final int? vsid;

  /// The HLS master playlist, built from the room data's `videoServerUrl`;
  /// null while the room is off-line.
  final Uri? master;

  /// Whether only signed-in paying viewers can watch.
  bool get isPrivate => status == 'private' || status == 'group';
}

/// What a RoyalCams danmaku connection needs to join one room's chat: the
/// slug only. The guest and the room key are asked for by the connection
/// itself (`amf.php`), because they expire with the page.
@immutable
final class RoyalDanmakuArgs {
  /// Creates the arguments.
  const new({required this.slug});

  /// The room's page slug, which is also its chat room.
  final String slug;

  @override
  String toString() => 'RoyalDanmakuArgs($slug)';
}

/// One `#EXT-X-STREAM-INF` variant of a RoyalCams master playlist.
@immutable
final class RoyalVariant {
  /// Creates the variant.
  const new(this.url, {this.width, this.height, this.bandwidth});

  /// The variant playlist.
  final String url;

  /// Its width, when the master says.
  final int? width;

  /// Its height, when the master says.
  final int? height;

  /// Its bandwidth, when the master says.
  final int? bandwidth;
}

/// RoyalCams (royalcamslive.com, the BongaCams white label): the pages, the
/// room data endpoint and their parsers. Listings and search are
/// server-rendered HTML; a room is the site's own `getRoomData` answer over
/// `amf.php`, which names the edge, its video server and the performer, so
/// no page is read to enter a room and nothing is signed.
abstract final class RoyalApi {
  /// The platform id.
  static const String site = _site;

  /// The site every page is read from.
  static const String web = 'https://royalcamslive.com';

  /// A desktop browser's identity: the mobile pages fold the grid into a
  /// feed with less in it.
  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/120.0.0.0 Mobile Safari/537.36';

  /// Headers of every page request.
  static const Map<String, String> headers = {
    'user-agent': userAgent,
    'accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
  };

  /// The site's Chinese mirror: the same backend, and the host the app links
  /// a room to (the white label has no `/cam/` prefix there).
  static const String cn = 'https://cn.royalcams.com';

  /// The room page of [slug] on [cn]: where the app opens a room, and the
  /// page its chat belongs to.
  static Uri webPageUrl(String slug) => Uri.parse('$cn/${Uri.encodeComponent(slug)}');

  /// The `getRoomData` endpoint, dated so no proxy caches it.
  static Uri roomDataUrl(DateTime now) =>
      Uri.parse('$cn/tools/amf.php').replace(queryParameters: {'t': '${now.millisecondsSinceEpoch}'});

  /// Headers of the room data request: the site's own XHR.
  static Map<String, String> roomDataHeaders(String slug) => {
    'user-agent': userAgent,
    'x-requested-with': 'XMLHttpRequest',
    'referer': webPageUrl(slug).toString(),
    'content-type': 'application/x-www-form-urlencoded; charset=utf-8',
  };

  /// The form body of the room data request. `args[]` repeats and is read by
  /// position (slug, `1` for the public room, an empty third); a map would
  /// collapse the repeats and the answer would be the default room.
  static String roomDataBody(String slug) =>
      ['method=getRoomData', 'args[]=${Uri.encodeQueryComponent(slug)}', 'args[]=1', 'args[]='].join('&');

  /// The address that answers the picture of a chat code: the site's own
  /// smile search, the one its chat panel calls for the codes its users
  /// uploaded ("User Submitted GIFs": `:neznost`, `:open_dk`), which are in
  /// no built-in table.
  static Uri emoteUrl(String code) =>
      Uri.parse('$cn/smile-autocompleter').replace(queryParameters: {'q': code.startsWith(':') ? code.substring(1) : code, 'onlyGraphics': '1'});

  /// Headers of the smile search: an XHR of a desktop browser (the site
  /// answers the panel's JSON only to one).
  static Map<String, String> get emoteHeaders => {
    'user-agent': userAgent,
    'x-requested-with': 'XMLHttpRequest',
    'accept': 'application/json, text/javascript, */*; q=0.01',
  };

  /// The host the pictures of the codes are served from (`/smiley/07/55/x.gif`).
  static const String pictureHost = 'https://i.bgicdn.com';

  /// The picture of [code] out of the smile search's answer: the entry whose
  /// `sh` is exactly [code] — the search matches on a prefix, so `:open_dk`
  /// answers `:open_dk11` — and its `ur` on [pictureHost]. Null when the
  /// answer names no such code.
  static String? emotePicture(String code, Object? body) {
    final decoded = body is String ? (jsonDecode(body) as Object?) : body;
    if (decoded is! List) return null;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      if (entry['sh'] != code) continue;
      final path = entry['ur']?.toString().trim() ?? '';
      if (path.isEmpty) continue;
      final uri = Uri.tryParse(path);
      if (uri == null) continue;
      return uri.hasScheme ? uri.toString() : '$pictureHost${path.startsWith('/') ? '' : '/'}$path';
    }
    return null;
  }

  /// The site's chat data of [slug]: its mini profile lists the tags the chat
  /// header shows (`Interests:`), which `getRoomData` leaves out.
  static Uri chatDataUrl(String slug) =>
      Uri.parse('$cn/get-member-chat-data').replace(queryParameters: {'username': slug, 'withMiniProfile': '1', 'liveTab': 'all'});

  /// A desktop browser's identity for the chat data request: the mobile pages
  /// answer without the mini profile, so a mobile user agent would get no
  /// tags at all.
  static const String desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/120.0.0.0 Safari/537.36';

  /// Headers of the chat data request: the site's own XHR.
  static Map<String, String> chatDataHeaders(String slug) => {
    'user-agent': desktopUserAgent,
    'x-requested-with': 'XMLHttpRequest',
    'accept': 'application/json, text/javascript, */*; q=0.01',
    'referer': webPageUrl(slug).toString(),
  };

  /// The site's listing: the rooms of one tab, a page at a time. It is the
  /// only room list that carries the concurrent viewers.
  ///
  /// The filter is one of two, and the site keeps them apart: [category] is a
  /// curated catalogue code (`asian`, `big-tits`), which an interest is not,
  /// and [tag] is an interest of the chat header (`dancing`). A value the
  /// site does not know is dropped and the whole tab comes back, so neither
  /// is ever guessed.
  static Uri listingUrl({required String tab, required int offset, required int limit, String? category, String? tag}) =>
      Uri.parse('$cn/tools/listing_v3.php').replace(
        queryParameters: {
          'livetab': tab,
          'category': ?category,
          'tag': ?tag,
          'offset': '$offset',
          'limit': '$limit',
        },
      );

  /// The rooms of [slugs] in one answer (`h=`): the batch a follow list is
  /// refreshed with. The site caps it at ten rooms per request
  /// ([batchLimit]); a longer list is answered with the first ten only.
  static Uri batchUrl(List<String> slugs) => Uri.parse('$cn/tools/listing_v3.php').replace(
    queryParameters: {'offset': '0', 'limit': '$batchLimit', 'h': slugs.join(',')},
  );

  /// The most rooms one batch request answers.
  static const int batchLimit = 10;

  /// Headers of the listing: the site's own XHR (without it the answer is
  /// `null`).
  static Map<String, String> listingHeaders({required String tab, String? tag}) => {
    'user-agent': userAgent,
    'x-requested-with': 'XMLHttpRequest',
    'accept': 'application/json, text/javascript, */*; q=0.01',
    'referer': tag == null ? '$cn/$tab' : '$cn/$tab/tags/${Uri.encodeComponent(tag)}',
  };

  /// The page of a tag listing answer, or null when it is not one.
  static RoyalListing? listing(Object? body) {
    if (body is! Map) return null;
    if (body['status'] != 'success') return null;
    final models = body['models'];
    if (models is! List) return null;
    final cards = <RoyalCard>[];
    final seen = <String>{};
    for (final model in models) {
      if (model is! Map) continue;
      final slug = _text(model['username']);
      if (!isSlug(slug) || !seen.add(slug)) continue;
      final name = _clean(_text(model['display_name']));
      final thumb = _text(model['thumb_image']);
      cards.add(
        RoyalCard(
          slug: slug,
          name: name.isEmpty ? slug : name,
          // The listing leaves the picture's extension open.
          avatar: thumb.isEmpty ? '' : _absolute(thumb.replaceAll('{ext}', 'jpg')),
          isLive: _isLive(model),
          viewers: _intOrNull(model['viewers']),
        ),
      );
    }
    final total = _intOrNull(body['total_count']) ?? cards.length;
    return RoyalListing(cards: cards, total: total < cards.length ? cards.length : total);
  }

  /// Whether a listing entry is a live room.
  ///
  /// The answer carries no flag of its own: the room is `public` even when
  /// the model is away, and a stopped room keeps its picture and its edge.
  /// What does tell is the concurrent viewers (a live room is never at zero
  /// in the answers seen) and the low bit of `f`, which the site sets for a
  /// streaming model; either is enough.
  static bool _isLive(Map<Object?, Object?> model) {
    if (_text(model['room']) == 'offline') return false;
    final viewers = _intOrNull(model['viewers']);
    final flags = _intOrNull(model['f']);
    if (viewers == null && flags == null) return true;
    return (viewers ?? 0) > 0 || ((flags ?? 0) & 1) == 1;
  }

  /// The performer's profile out of the same chat data answer
  /// (`result.miniProfile.profileDetails`): the country flag the site shows
  /// beside the room and the age it puts after the name. `getRoomData` carries
  /// neither, so this is the only place they come from.
  static RoyalProfile? profile(Object? body) {
    if (body is! Map) return null;
    final result = body['result'];
    final mini = result is Map ? result['miniProfile'] : null;
    final details = mini is Map ? mini['profileDetails'] : null;
    if (details is! Map) return null;
    final age = _age(details['age']);
    final country = _country(details['languages']);
    if (age == null && country.isEmpty) return null;
    return RoyalProfile(age: age, country: country);
  }

  /// The age out of the site's `{"value": {"text": "24 years"}}` (the label is
  /// translated, the number is not).
  static int? _age(Object? field) {
    final value = field is Map ? field['value'] : null;
    final text = value is Map ? _text(value['text']) : '';
    return int.tryParse(RegExp(r'\d{1,3}').firstMatch(text)?.group(0) ?? '');
  }

  /// The flag's code out of the profile's languages (`countryFlag.code`), the
  /// first one that has a flag: the site shows one flag, its first language's.
  static String _country(Object? languages) {
    final items = languages is Map ? languages['items'] : null;
    if (items is! List) return '';
    for (final item in items) {
      if (item is! Map) continue;
      final flag = item['countryFlag'];
      final code = flag is Map ? _text(flag['code']).trim().toLowerCase() : '';
      if (RegExp(r'^[a-z]{2}$').hasMatch(code)) return code;
    }
    return '';
  }

  /// The flag of [country] as an emoji (`gb` → 🇬🇧): a two-letter code turned
  /// into its two regional indicators, empty for anything else.
  static String flagEmoji(String country) {
    if (!RegExp(r'^[a-z]{2}$').hasMatch(country)) return '';
    const base = 0x1F1E6 - 0x61;
    return String.fromCharCodes([for (final unit in country.codeUnits) base + unit]);
  }

  /// The room's own tag: the site shows a row of interests above its chat,
  /// and the app names the room by the first of them.
  static RoyalTag? tag(Object? body) {
    final first = _tagLinks(body).firstOrNull;
    if (first == null) return null;
    final segments = Uri.tryParse(first.url)?.pathSegments ?? const <String>[];
    // `/female/tags/dancing`: the tab first, the code after `tags`.
    final (tab, code) = switch (segments) {
      [final tab, 'tags', final code, ...] => (tab, code),
      _ => ('', ''),
    };
    if (code.isEmpty) return null;
    final name = _clean(first.text);
    return RoyalTag(tab: tab, code: code, name: name.isEmpty ? code : name, icon: _icon(first.icon));
  }

  /// The size the tag icons are served at (their only one; 2x doubles it).
  static const String tagIconSize = '16';

  /// The icon of a tag by [code] (`https://…/images/tags/default/dancing/16/
  /// 2x/img.webp`): the site serves one size only, for the tags that have a
  /// picture at all ([RoyalTag.icon] names the same template per room).
  static String tagIconUrl(String code) =>
      '$mediaBase/images/tags/default/$code/$tagIconSize/2x/img.webp';

  /// A tag icon URL out of the site's template ([RoyalTag.icon]), or empty
  /// when the template names no picture.
  static String _icon(String template) {
    if (template.isEmpty) return '';
    return _absolute(
      template.replaceAll('{size}', tagIconSize).replaceAll('{ext}', 'webp'),
    );
  }

  /// The icon template of one tag entry (`icon.src`), or empty.
  static String _tagIcon(Object? entry) {
    if (entry is! Map) return '';
    final icon = entry['icon'];
    return icon is Map ? _text(icon['src']) : '';
  }

  static List<({String url, String text, String icon})> _tagLinks(Object? body) {
    if (body is! Map) return const [];
    final result = body['result'];
    final profile = result is Map ? result['miniProfile'] : null;
    final tags = profile is Map ? profile['tags'] : null;
    final list = tags is Map ? tags['tags'] : null;
    if (list is! List) return const [];
    return [
      for (final entry in list)
        if (entry is Map && entry['link'] is Map<Object?, Object?>)
          (
            url: _text((entry['link']! as Map<Object?, Object?>)['url']),
            text: _text((entry['link']! as Map<Object?, Object?>)['text']),
            icon: _tagIcon(entry),
          ),
    ];
  }

  /// The tags of a chat data answer (`result.miniProfile.tags.tags[].link.text`),
  /// in the order the site lists them.
  static List<String> tags(Object? body) {
    if (body is! Map) return const [];
    final result = body['result'];
    final profile = result is Map ? result['miniProfile'] : null;
    final tags = profile is Map ? profile['tags'] : null;
    final list = tags is Map ? tags['tags'] : null;
    if (list is! List) return const [];
    final seen = <String>{};
    return [
      for (final entry in list)
        if (entry is Map)
          if (entry['link'] case final Map<Object?, Object?> link)
            if (_clean(_text(link['text'])) case final String text)
              if (text.isNotEmpty && seen.add(text.toLowerCase())) text,
    ];
  }

  /// The edge number of a `getRoomData` answer's `localData.vsid` (the site
  /// sends a string): it serves both the master and the live snapshot.
  static int? edge(Object? value) => switch (value) {
    final int number => number,
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  /// The live snapshot of [slug]'s room, taken from the edge [vsid]: the
  /// site's own player poster (`stream_<slug>.jpg`, dated so it is not
  /// cached between frames).
  static Uri snapshotUrl(int vsid, String slug, DateTime now) => Uri.parse(
    'https://mobile-edge$vsid.bcvcdn.com/stream_${Uri.encodeComponent(slug)}.jpg'
    '?t=${now.millisecondsSinceEpoch ~/ 1000}',
  );

  /// Request headers for a media playlist (the CDN wants the site's referer).
  static Map<String, String> mediaHeaders(String slug) => {
    'user-agent': userAgent,
    'referer': webPageUrl(slug).toString(),
  };

  /// The model page of [slug].
  static Uri roomPageUrl(String slug) => Uri.parse('$web/cam/${Uri.encodeComponent(slug)}');

  /// The search page for [keyword].
  static Uri searchUrl(String keyword) => Uri.parse('$web/search/performer').replace(queryParameters: {'q': keyword});

  /// Characters a slug may hold: the platform's own pages use letters,
  /// digits, `-` and `_`.
  static final RegExp _slug = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// Whether [text] is a slug.
  static bool isSlug(String text) => _slug.hasMatch(text);

  /// The slug of a model page link, or null. The white label's pages are
  /// `/cam/<slug>`; the `cn` mirror's are `/<slug>`.
  static String? slugFromUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final segments = uri.pathSegments;
    final String? slug;
    if (host == Uri.parse(cn).host) {
      slug = segments.isEmpty ? null : segments.first;
    } else if (host == 'royalcamslive.com' || host.endsWith('.royalcamslive.com')) {
      if (segments.length < 2 || segments.first != 'cam') return null;
      slug = segments[1];
    } else {
      return null;
    }
    return slug != null && isSlug(slug) ? slug : null;
  }

  /// Whether an element is one of the listing's model cards (the styled
  /// class name carries a per-renderer hash, so it is matched by prefix).
  static bool _isCard(HtmlElement element) => element.classes.any((name) => name.contains('CamCardStyled'));

  /// The cards of a listing page, in page order.
  static List<RoyalCard> cards(String html) {
    final root = HtmlElement.parseFragment(html);
    final cards = <RoyalCard>[];
    final seen = <String>{};
    for (final element in root.queryAll(_isCard)) {
      final link = element.query((child) => child.tag == 'a' && (child.attributes['href'] ?? '').startsWith('/cam/'));
      final href = link?.attributes['href'];
      if (href == null) continue;
      final slug = href.substring('/cam/'.length).split(RegExp('[?#/]')).first;
      if (!isSlug(slug) || !seen.add(slug)) continue;
      final image = element.query((child) => child.tag == 'img' && (child.attributes['src'] ?? '').isNotEmpty);
      cards.add(
        RoyalCard(
          slug: slug,
          name: _clean(link!.text),
          avatar: image?.attributes['src'] ?? '',
          isLive: element.query((child) => child.attributes['data-testid'] == 'live-indicator') != null,
        ),
      );
    }
    return cards;
  }

  /// The room a `getRoomData` answer describes; null when the answer is not
  /// one (no performer, or no usable slug).
  ///
  /// The answer carries everything the room needs: the performer's `isOnline`
  /// and `showType`, the picture, and — for a live room — the edge
  /// (`localData.vsid`) whose `videoServerUrl` serves the master at
  /// `/hls/stream_<slug>/playlist.m3u8`.
  static RoyalRoom? room(Object? body) {
    if (body is! Map) return null;
    final performer = body['performerData'];
    final local = body['localData'];
    if (performer is! Map) return null;
    final slug = _text(performer['username']);
    if (!isSlug(slug)) return null;
    final name = _clean(_text(performer['displayName']));
    final status = _text(performer['showType']);
    final online = performer['isOnline'] == true;
    final picture = _text(performer['avatarUrl']);
    final server = local is Map ? _text(local['videoServerUrl']) : '';
    return RoyalRoom(
      slug: slug,
      name: name.isEmpty ? slug : name,
      isLive: online,
      status: status.isEmpty ? 'public' : status,
      avatar: picture.isEmpty ? '' : _absolute(picture),
      vsid: local is Map ? edge(local['vsid']) : null,
      master: online && server.isNotEmpty ? masterUrl(server, slug) : null,
    );
  }

  /// The master playlist of [slug] on the video server the room data names
  /// (`//live-edge68-rn.bcvcdn.com` → `https://…/hls/stream_<slug>/playlist.m3u8`).
  static Uri? masterUrl(String server, String slug) {
    final base = server.startsWith('//') ? 'https:$server' : server;
    final trimmed = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return Uri.tryParse('$trimmed/hls/stream_${Uri.encodeComponent(slug)}/playlist.m3u8');
  }

  /// The picture base: the room data gives `avatarUrl` as a path.
  static const String mediaBase = 'https://i.bgicdn.com';

  static String _absolute(String url) => url.startsWith('http') ? url : '$mediaBase$url';

  /// The variants of a master playlist, cheapest last; an unreadable master
  /// gives the whole text as one variant so the room still plays.
  static List<RoyalVariant> variants(String master, {required Uri source}) {
    final variants = <RoyalVariant>[];
    final lines = const LineSplitter().convert(master);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
      final attributes = line.substring('#EXT-X-STREAM-INF:'.length);
      String? next;
      for (var j = i + 1; j < lines.length; j++) {
        final candidate = lines[j].trim();
        if (candidate.isEmpty || candidate.startsWith('#')) continue;
        next = candidate;
        break;
      }
      if (next == null) continue;
      final resolution = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(attributes);
      final bandwidth = RegExp(r'BANDWIDTH=(\d+)').firstMatch(attributes);
      variants.add(
        RoyalVariant(
          source.resolve(next).toString(),
          width: resolution == null ? null : int.tryParse(resolution.group(1)!),
          height: resolution == null ? null : int.tryParse(resolution.group(2)!),
          bandwidth: bandwidth == null ? null : int.tryParse(bandwidth.group(1)!),
        ),
      );
    }
    variants.sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    return variants;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static int? _intOrNull(Object? value) => switch (value) {
    final int number => number,
    final double number => number.round(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  static String _clean(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();
}
