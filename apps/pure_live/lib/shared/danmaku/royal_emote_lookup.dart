import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// The pictures of ROYAL's codes that are not in its built-in table.
///
/// The site's table (`royalEmotes`) holds the emoticons every room has; the
/// rest — `:neznost`, `:open_dk` and the other thousands a user uploaded
/// ("User Submitted GIFs" in the site's own smile panel) — the site resolves
/// by name: `GET /smile-autocompleter?q=neznost&onlyGraphics=1` answers the
/// entry, whose `ur` is the file (`/smiley/07/55/neznost.gif`, which the
/// picture host serves as a GIF).
///
/// A message is split into pieces synchronously, so a code is resolved the
/// first time it is seen and its picture is used from the next layout on: the
/// code's text stands in until the answer is in (once per code — the answer,
/// and a failure, are kept).
abstract final class RoyalEmoteLookup {
  /// The pictures found so far, by code (`:neznost`).
  static final Map<String, String> _urls = {};

  /// The codes being resolved, so a busy chat asks once.
  static final Set<String> _pending = {};

  /// When a code answered nothing, and until when it is not asked again.
  static final Map<String, DateTime> _failedAt = {};

  /// How long a code that answered nothing is left alone.
  static const Duration failureMemory = Duration(minutes: 10);

  /// How many codes are resolved at once (a room can write many at once).
  static const int maxPending = 8;

  /// The site's own lookup endpoint.
  static const String base = 'https://cn.royalcams.com';

  /// The host the pictures are served from (`i.bgicdn.com/smiley/…`).
  static const String pictureHost = 'https://i.bgicdn.com';

  /// The pattern of a code a chat line writes (`:neznost`, `:open_dk`).
  static final RegExp codePattern = RegExp(r':[A-Za-z0-9_\-]{2,24}\b');

  /// Bumped when a picture is found, so a layout made before it is made again.
  /// A chat line parsed before the answer is parsed once more after it.
  static final ValueNotifier<int> revision = ValueNotifier(0);

  /// The picture of [code] (`:neznost`) when it is known, else null.
  static String? urlOf(String code) => _urls[code];

  /// The pictures of the codes in [text] that are already known, and a lookup
  /// for each one that is not — [known] holds the codes the site's own table
  /// already gave a picture for, which are never asked for.
  static Map<String, String> resolveIn(String text, [Map<String, Object?> known = const {}]) {
    if (!text.contains(':')) return const {};
    final found = <String, String>{};
    for (final match in codePattern.allMatches(text)) {
      final code = match.group(0)!;
      if (known.containsKey(code)) continue;
      if (_urls[code] case final url?) {
        found[code] = url;
        continue;
      }
      request(code);
    }
    return found;
  }

  /// Asks the site for [code]'s picture (once; a failure is remembered).
  @visibleForTesting
  static void request(String code) {
    if (code.length < 3 || _pending.contains(code) || _pending.length >= maxPending) return;
    final failed = _failedAt[code];
    if (failed != null) {
      if (DateTime.now().isBefore(failed)) return;
      _failedAt.remove(code);
    }
    _pending.add(code);
    unawaited(_ask(code));
  }

  static Future<void> _ask(String code) async {
    try {
      final response = await http
          .get(
            Uri.parse('$base/smile-autocompleter').replace(
              queryParameters: {'q': code.substring(1), 'onlyGraphics': '1'},
            ),
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
                  'Chrome/120.0.0.0 Safari/537.36',
              'X-Requested-With': 'XMLHttpRequest',
              'Accept': 'application/json, text/javascript, */*; q=0.01',
            },
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final url = _picture(code, response.body);
        if (url != null) {
          _urls[code] = url;
          revision.value++;
          return;
        }
      }
    } on Object {
      // A chat line keeps its code; the next room asks again.
    } finally {
      _pending.remove(code);
    }
    _failedAt[code] = DateTime.now();
  }

  /// The picture of [code] out of the site's answer: the entry whose `sh` is
  /// exactly the code (the endpoint matches on a prefix, so `:love` also
  /// answers `:love-1`), its `ur` on the picture host.
  static String? _picture(String code, String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (decoded is! List) return null;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      if (entry['sh'] != code) continue;
      final url = entry['ur']?.toString().trim() ?? '';
      if (url.isEmpty) continue;
      // The site serves the animation as a GIF; a still next to it is not
      // what the chat shows.
      return url.startsWith('/') ? '$pictureHost$url' : url;
    }
    return null;
  }

  /// Forgets everything (a test, or a new session).
  @visibleForTesting
  static void reset() {
    _urls.clear();
    _pending.clear();
    _failedAt.clear();
    revision.value = 0;
  }
}
