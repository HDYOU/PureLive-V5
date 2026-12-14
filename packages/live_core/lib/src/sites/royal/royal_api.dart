import 'dart:convert';

import 'package:live_core/src/html.dart';
import 'package:meta/meta.dart';

const _site = 'royal';

/// One model card of a RoyalCams listing page.
@immutable
final class RoyalCard {
  /// Creates the card.
  const new({required this.slug, required this.name, required this.avatar, required this.isLive});

  /// The model's page slug (`/cam/<slug>`), the room id.
  final String slug;

  /// The name the page shows.
  final String name;

  /// The profile picture, or empty.
  final String avatar;

  /// Whether the card carries the live indicator.
  final bool isLive;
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
    this.streamFeedUrl,
  });

  /// The page slug, the room id.
  final String slug;

  /// The name the page shows.
  final String name;

  /// Whether the model is broadcasting (`live` and a public status).
  final bool isLive;

  /// The platform's own status word (`public`, `private`, `offline`...).
  final String status;

  /// The profile picture, or empty.
  final String avatar;

  /// The HLS master playlist the page hands out, when it names one.
  final String? streamFeedUrl;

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

/// RoyalCams (royalcamslive.com, the BongaCams white label): the pages and
/// their parsers. Server-rendered HTML, no cookie; every model page hands
/// out its own HLS master playlist, so nothing is signed and no API key is
/// needed.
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

  /// `localData.vsid` of a `getRoomData` answer: the edge number that serves
  /// the room's master and its live snapshot; null when the answer has none.
  static int? vsid(Object? body) {
    if (body is! Map) return null;
    final local = body['localData'];
    if (local is! Map) return null;
    final vsid = local['vsid'];
    return switch (vsid) {
      final int number => number,
      final String text => int.tryParse(text.trim()),
      _ => null,
    };
  }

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
    'referer': roomPageUrl(slug).toString(),
  };

  /// The most cards a listing page has.
  static const int pageSize = 60;

  /// A listing page: [path] is a catalogue path (`girls`, `girls/asian`,
  /// `couples`...).
  static Uri listUrl(String path, int page) =>
      Uri.parse('$web/cams/${path.isEmpty ? 'girls' : path}?p=${page < 1 ? 1 : page}');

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

  /// Whether a listing page has a page after it: full, or a next-page link.
  static bool hasNextPage(String html, List<RoyalCard> cards) {
    if (cards.length < pageSize) return false;
    final root = HtmlElement.parseFragment(html);
    final next = root.query((element) {
      final label = (element.attributes['rel'] ?? '').toLowerCase();
      final name = (element.attributes['aria-label'] ?? '').toLowerCase();
      return element.tag == 'a' && (label == 'next' || name == 'next');
    });
    return next == null || (next.attributes['href'] ?? '').isNotEmpty;
  }

  /// The room a model page describes; throws [FormatException] when the page
  /// is not one.
  static RoyalRoom room(String html) {
    final root = HtmlElement.parseFragment(html);
    // The page hands the player its own state, performer included; the whole
    // object is ordinary JSON (its `\u002F` escapes decode to `/`).
    final performer = _performerJson(html);
    if (performer == null) throw const FormatException('No performer in the page');
    final slug = _text(performer['nameClean']);
    final name = _text(performer['name']);
    if (slug.isEmpty) throw const FormatException('No slug in the page');
    final status = _text(performer['status']);
    final image = root.query((element) => element.tag == 'meta' && element.attributes['property'] == 'og:image');
    return RoyalRoom(
      slug: slug,
      name: name.isEmpty ? slug : name,
      // `live` says the cam is up; a private or group show has no public
      // stream, so it reads as not watchable.
      isLive: performer['live'] == true && (status.isEmpty || status == 'public' || status == 'pv'),
      status: status,
      avatar: image?.attributes['content'] ?? '',
      streamFeedUrl: switch (_text(performer['streamFeedUrl'])) {
        final url when url.startsWith('http') => url,
        _ => null,
      },
    );
  }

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

  /// The `performer` object of a model page: the text after `"performer":`
  /// up to its matching brace, decoded.
  static Map<String, Object?>? _performerJson(String html) {
    final at = html.indexOf('"performer":{');
    if (at < 0) return null;
    final start = at + '"performer":'.length;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < html.length; i++) {
      final char = html[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == r'\') {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      switch (char) {
        case '"':
          inString = true;
        case '{':
          depth++;
        case '}':
          depth--;
          if (depth == 0) {
            try {
              final decoded = jsonDecode(html.substring(start, i + 1));
              return decoded is Map<String, Object?> ? decoded : null;
            } on FormatException {
              return null;
            }
          }
      }
    }
    return null;
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static String _clean(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();
}
