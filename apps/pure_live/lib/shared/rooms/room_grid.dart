import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:live_core/live_core.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/network.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/i18n/i18n.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_path.dart';
import 'package:pure_live/shared/rooms/paging.dart';
import 'package:pure_live/shared/rooms/room_cards.dart';
import 'package:pure_live/shared/rooms/room_feed.dart';
import 'package:pure_live/shared/rooms/room_live_alert.dart';
import 'package:pure_live/shared/rooms/room_menu.dart';
import 'package:pure_live/shared/rooms/room_texts.dart';

// The room grids of the browsing pages (docs/A-界面设计/A09-浏览界面/A09.1-房间卡片–U.4e): the
// card, the columns, the skeleton, the jump buttons and a whole feed page
// (popular, area rooms) with its states, phone paging and desktop pages.

/// The padding around a room grid and between the page edge and its cards
/// (U.4a c15: 6 on every page, like 3.x's popular page).
const double roomGridPadding = 6;

/// How a room grid lays out its cards.
@immutable
final class RoomGridGeometry {
  /// Works the geometry out (UI_PLAN §5.3 columns; the card height from the
  /// card settings and the text size).
  factory of(
    BuildContext context, {
    required double width,
    required double spacing,
    required RoomCardAppearance appearance,
    LiveFontSizes fontSizes = const LiveFontSizes(),
    bool dense = true,
    double? minItemWidth,
    int minColumns = 2,
    int maxColumns = 8,
  }) {
    final windowWidth = MediaQuery.sizeOf(context).width;
    final columns = GridColumns.count(
      width: width,
      minItemWidth: minItemWidth ?? GridColumns.roomMinWidth(windowWidth),
      spacing: spacing,
      min: minColumns,
      max: maxColumns,
    );
    final itemWidth = GridColumns.itemWidth(width: width, columns: columns, spacing: spacing);
    final extent = LiveRoomCardMetrics.extent(
      itemWidth: itemWidth,
      dense: dense,
      appearance: appearance,
      textScaler: MediaQuery.textScalerOf(context),
      fontSizes: fontSizes,
    );
    // A whole number of logical pixels per row: every row then sits at the
    // same sub-pixel phase, so a slow glide does not re-rasterise each row's
    // text and cover out of step with the others.
    return RoomGridGeometry._(columns, itemWidth, extent.ceilToDouble());
  }

  /// Uses the current device's independent card density. Mobile large cards
  /// may use one column; the standard preset keeps the existing minimum.
  factory ofGrid(
    BuildContext context,
    WidgetRef ref, {
    required double width,
    required double spacing,
    required RoomCardAppearance appearance,
    LiveFontSizes fontSizes = const LiveFontSizes(),
    bool dense = true,
    double? minItemWidth,
    int minColumns = 2,
    bool follows = false,
    bool? phone,
  }) {
    final size = watchRoomCardSize(ref, follows: follows, phone: phone);
    final windowWidth = MediaQuery.sizeOf(context).width;
    final mobile = phone ?? isPhoneDevice;
    final scale = mobile && size == RoomCardSize.large ? 1.5 : size.scale;
    return RoomGridGeometry.of(
      context,
      width: width,
      spacing: spacing,
      appearance: appearance,
      fontSizes: fontSizes,
      dense: dense,
      minItemWidth: (minItemWidth ?? GridColumns.roomMinWidth(windowWidth)) * scale,
      minColumns: mobile && size != RoomCardSize.standard ? 1 : minColumns,
      maxColumns: size.maxColumns,
    );
  }

  const new _(this.columns, this.itemWidth, this.extent);

  /// Columns.
  final int columns;

  /// The width of a card.
  final double itemWidth;

  /// The height of a card.
  final double extent;

  /// The grid delegate with [spacing] between columns and [mainSpacing]
  /// between rows.
  SliverGridDelegate delegate({required double spacing, required double mainSpacing}) =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: spacing,
        mainAxisSpacing: mainSpacing,
        mainAxisExtent: extent,
      );
}

/// How many rooms cover a grid area [height] high: the rows that reach it
/// times [columns] (V02.47's automatic page size). The last row may be only
/// partly on screen, so the page can scroll a little instead of leaving a
/// blank band under the cards.
int pageFillCount({required double height, required double extent, required int columns, required double spacing}) {
  if (columns <= 0) return 0;
  if (!height.isFinite || height <= 0) return columns;
  final usable = math.max(0, height - roomGridPadding * 2);
  final rows = ((usable + spacing) / (extent + spacing)).ceil().clamp(1, 20);
  return rows * columns;
}

/// The clock of the cards' time on air (UPGRADES "开播时间"; tests replace
/// it). Read when a card builds: the time follows the page's rebuilds, no
/// timer of its own.
final Provider<DateTime Function()> roomClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// At most this many grid cells mount their card in one frame; the rest show
/// the card's skeleton and mount on the next frames.
///
/// Cells enter the list a row at a time — two to six of them on one frame,
/// exactly where the list comes to rest. Each card reads four providers,
/// subscribes a cover and lays its title and chips out; four at a time keeps
/// that under a frame on a mid-range tablet, and the skeletons look like the
/// cards arriving rather than a stutter.
const int gridCellsPerFrame = 4;

/// The grid's cache extent, in pixels: enough to build the next row before
/// it enters the viewport, and few enough that a glide does not pay for rows
/// it never reaches (a tablet's row is about 260 high, a phone's 200).
const double gridCacheExtent = 150;

/// The cells one frame may mount ([gridCellsPerFrame]); a cell over it shows
/// the skeleton and asks again on the next frame.
final class GridCellBudget {
  /// A budget of [limit] cells a frame.
  new({this.limit = gridCellsPerFrame});

  /// The cells one frame may mount.
  final int limit;

  int _used = 0;
  bool _resetScheduled = false;
  final Set<VoidCallback> _waiting = {};

  /// Uses one of the frame's cells; false when the frame is full, in which
  /// case [again] runs on the next frame (the cell shows the skeleton now).
  bool take(VoidCallback again) {
    if (!_resetScheduled) {
      _resetScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _resetScheduled = false;
        _used = 0;
        final waiting = _waiting.toList();
        _waiting.clear();
        // Draining the frame starts the next one: the denied cells mount
        // there, four more each frame.
        for (final wake in waiting) {
          wake();
        }
      });
    }
    if (_used >= limit) {
      _waiting.add(again);
      return false;
    }
    _used++;
    return true;
  }
}

/// The card of [room] with the page's settings: opens the room on tap and
/// the card dialog on long press or right click (U.4a). A live room with a
/// start time says how long it is on air after the streamer, on every page
/// (follows, popular, area rooms, search; 7-9, 10-3, 25-12, 33-7).
class RoomGridCard extends ConsumerStatefulWidget {
  /// Creates the card.
  const new({
    required this.room,
    this.mixedPlatforms = false,
    this.dense = true,
    this.statusPending = false,
    this.statusPendingLabel,
    this.now,
    this.onOpen,
    this.follow = false,
    this.sourceRooms = const [],
    this.coverWidth,
    this.budget,
    super.key,
  });

  /// The room.
  final LiveRoom room;

  /// The grid cell's width: the card's cover decodes at that size.
  final double? coverWidth;

  /// Current visible browsing source offered for explicit batch presets.
  final List<LiveRoom> sourceRooms;

  /// A card of the follows page: its own "开播提醒" in the menu and the bell
  /// while on (A09.13; Android, as "开播提醒").
  final bool follow;

  /// The list mixes platforms (the platform badge's "automatic").
  final bool mixedPlatforms;

  /// The small card.
  final bool dense;

  /// The live status is being checked.
  final bool statusPending;

  /// Words of the [statusPending] badge.
  final String? statusPendingLabel;

  /// "Now" of the time on air; null reads [roomClockProvider].
  final DateTime? now;

  /// Opens the room; null opens it as a page.
  final VoidCallback? onOpen;

  /// How many cells may mount in one frame; null mounts at once (every page
  /// but the grids).
  final GridCellBudget? budget;

  @override
  ConsumerState<RoomGridCard> createState() => _RoomGridCardState();
}

class _RoomGridCardState extends ConsumerState<RoomGridCard> {
  /// The cell's card is on screen (it was inside the budget's frame).
  bool _admitted = false;

  @override
  Widget build(BuildContext context) {
    final room = widget.room;
    final budget = widget.budget;
    if (!_admitted) {
      // Cells mount in a row when the list stops; six covers resolving and
      // six cards laying their text out on one frame is the hitch right
      // after it. The ones over the budget wait a frame, showing the card's
      // own static skeleton, and ask again there.
      if (budget != null && !budget.take(() {
        if (mounted) setState(() {});
      })) {
        return RoomCardSkeleton(appearance: watchCardAppearance(ref), dense: widget.dense);
      }
      _admitted = true;
    }
    final policy = watchAudiencePolicy(ref);
    final appearance = watchCardAppearance(ref);
    final alerts = widget.follow && liveAlertsAvailable;
    final bell =
        alerts &&
        watchSetting(ref, Settings.liveAlertEnabled) &&
        watchSetting(ref, Settings.liveAlertRoomKeys).contains(room.identityKey);
    final store = ref.read(storeProvider);
    final card = LiveRoomCard(
      data: policy.cardOf(room, now: widget.now ?? ref.read(roomClockProvider)()),
      // Issue #10: on every other page a followed room has its heart.
      followed: !widget.follow && (ref.watch(followKeysProvider).value?.contains(room.identityKey) ?? false),
      appearance: appearance,
      dense: widget.dense,
      coverWidth: widget.coverWidth,
      // The grid's cards are the ones that enter the cache extent during a
      // glide; their covers wait for the list to rest (see
      // [DeferWhileScrolling]).
      deferCover: true,
      mixedPlatforms: widget.mixedPlatforms,
      statusPending: widget.statusPending,
      statusPendingLabel: widget.statusPendingLabel,
      onTap: widget.onOpen ?? () => unawaited(AppNavigator.toLiveRoomDetail(liveRoom: room)),
      onLongPress: () => unawaited(
        showRoomMenu(
          context,
          store: store,
          room: room,
          sourceRooms: widget.sourceRooms,
          actions: [if (alerts) roomLiveAlertAction(context, store: store, room: room)],
        ),
      ),
    );
    if (!bell) return card;
    return Stack(
      children: [
        card,
        const Positioned(top: 6, right: 6, child: IgnorePointer(child: RoomLiveAlertBell())),
      ],
    );
  }
}

/// Static placeholder cards filling the box while the first rooms load
/// (U.4a c8): the columns and the size of the real cards, so nothing jumps
/// when they arrive.
class RoomGridSkeleton extends ConsumerWidget {
  /// Creates the placeholder.
  const new({this.dense = true, this.minItemWidth, this.minColumns = 2, super.key});

  /// The small card.
  final bool dense;

  /// The smallest card (the follows page's large cards).
  final double? minItemWidth;

  /// The fewest columns.
  final int minColumns;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appearance = watchCardAppearance(ref);
    final fontSizes = watchFontSizes(ref);
    final spacing = watchSetting(ref, Settings.crossAxisSpacing);
    final mainSpacing = watchSetting(ref, Settings.mainAxisSpacing);
    return LayoutBuilder(
      builder: (context, constraints) {
        final geometry = RoomGridGeometry.ofGrid(
          context,
          ref,
          width: constraints.maxWidth,
          spacing: spacing,
          appearance: appearance,
          fontSizes: fontSizes,
          dense: dense,
          minItemWidth: minItemWidth,
          minColumns: minColumns,
        );
        final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 800.0;
        final rows = (height / (geometry.extent + mainSpacing)).ceil().clamp(1, 20);
        return Semantics(
          key: const ValueKey('room-grid-skeleton'),
          label: i18n('refresh_loading'),
          child: GridView.builder(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.all(roomGridPadding),
            gridDelegate: geometry.delegate(spacing: spacing, mainSpacing: mainSpacing),
            itemCount: rows * geometry.columns,
            itemBuilder: (context, _) => RoomCardSkeleton(appearance: appearance, dense: dense),
          ),
        );
      },
    );
  }
}

/// "To top" and "to bottom" over a list once it scrolls (3.x
/// `BasePageView`'s mini buttons; U.4e c4, U.1c c20): live_ui's
/// [ScrollJumpButtons] with the app's words.
class JumpButtons extends StatelessWidget {
  /// Creates the buttons for [controller].
  const new({required this.controller, required this.heroTag, super.key});

  /// The list's position.
  final ScrollController controller;

  /// Unique per page (two lists may be alive at once).
  final String heroTag;

  @override
  Widget build(BuildContext context) => Padding(
    // Lists scroll behind the floating home bar; their controls must stay above it.
    padding: EdgeInsets.only(bottom: GlassBarInset.of(context)),
    child: ScrollJumpButtons(
      controller: controller,
      heroTag: heroTag,
      topTooltip: i18n('popular_to_top'),
      bottomTooltip: i18n('popular_to_bottom'),
    ),
  );
}

/// The mobile-data reminder above a list (3.x `_buildCellularBanner`, U.1c
/// c8: the reminder colour of the page-top bar): shown while the last load
/// ran on mobile data; ✕ hides it until the next such load, "不再显示" for
/// the session (3.x).
class MobileDataBanner extends ConsumerWidget {
  /// Creates the reminder.
  const new({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = watchSetting(ref, Settings.showCellularWarning);
    return ListenableBuilder(
      listenable: Listenable.merge([MobileDataNotice.onMobileData, MobileDataNotice.dismissed]),
      builder: (context, _) {
        if (!enabled || !MobileDataNotice.onMobileData.value || MobileDataNotice.dismissed.value) {
          return const SizedBox.shrink();
        }
        return StatusBanner(
          key: const ValueKey('mobile-data-notice'),
          kind: StatusBannerKind.warning,
          icon: AppIcons.mobileData,
          text: i18n('cellular_warning_msg'),
          actions: [
            (
              key: const ValueKey('mobile-data-never'),
              label: i18n('never_show'),
              onPressed: () => unawaited(ref.read(storeProvider).settings.set(Settings.showCellularWarning, false)),
            ),
          ],
          onClose: () => MobileDataNotice.onMobileData.value = false,
        );
      },
    );
  }
}

/// Reloads [onOnline] when the device gets a connection back (the offline
/// state says so, U.1c).
class ReloadWhenOnline extends ConsumerStatefulWidget {
  /// Watches the network around [child].
  const new({required this.onOnline, required this.child, super.key});

  /// The reload.
  final VoidCallback onOnline;

  /// The offline state.
  final Widget child;

  @override
  ConsumerState<ReloadWhenOnline> createState() => _ReloadWhenOnlineState();
}

class _ReloadWhenOnlineState extends ConsumerState<ReloadWhenOnline> {
  StreamSubscription<NetworkKind>? _changes;

  @override
  void initState() {
    super.initState();
    _changes = ref.read(networkChangesProvider).listen((kind) {
      if (kind != NetworkKind.none && mounted) widget.onOnline();
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The state of a list that failed to load (3.x `AppStatusView`, U.1c
/// c2–c5): a login for a platform that wants one (the restricted state,
/// "前往登录"), no network (the offline state; it reloads once connected),
/// else "加载失败" with the reason in one sentence, "重试" and the raw error
/// under "详情" (C4).
Widget loadErrorStatus(Object error, {required VoidCallback onRetry, bool compact = false}) {
  if (isLoginError(error)) {
    return AppStatusView(
      type: AppStatusType.restricted,
      compact: compact,
      title: i18n('login_required_title'),
      subtitle: i18n('login_required_subtitle'),
      buttonText: i18n('go_to_login'),
      buttonIcon: AppIcons.login,
      onButtonPressed: () => unawaited(AppNavigator.toNamed<void>(RoutePath.kSettingsAccount)),
      secondaryButtonText: i18n('retry'),
      onSecondaryButtonPressed: onRetry,
    );
  }
  if (error is Offline) {
    return ReloadWhenOnline(
      onOnline: onRetry,
      child: AppStatusView(
        type: AppStatusType.offline,
        compact: compact,
        buttonText: i18n('retry'),
        onButtonPressed: onRetry,
      ),
    );
  }
  return AppStatusView(
    type: AppStatusType.error,
    compact: compact,
    title: i18n('refresh_load_failed'),
    subtitle: describeLoadError(error),
    details: '$error',
    buttonText: i18n('retry'),
    onButtonPressed: onRetry,
  );
}

/// The bar over a list whose refresh failed while the old rooms stay (U.1c
/// c8, the error colour of the page-top bar; 3.x `MaterialBanner`): the
/// reason, "重试", "详情" (the raw error) and ✕.
Widget refreshErrorBanner(
  BuildContext context,
  Object error, {
  required Key key,
  required VoidCallback? onRetry,
  required VoidCallback onClose,
}) => StatusBanner(
  key: key,
  kind: StatusBannerKind.error,
  text: i18n('popular_refresh_failed', args: {'reason': describeLoadError(error)}),
  actions: [
    (key: null, label: i18n('retry'), onPressed: onRetry),
    (key: null, label: i18n('details'), onPressed: () => unawaited(showStatusDetails(context, '$error'))),
  ],
  onClose: onClose,
);

/// What an empty feed says.
typedef FeedEmptyWords = ({IconData icon, String title, String Function({required bool desktop}) subtitle});

/// One feed of rooms as a page body (3.x `BasePageView` over a room grid):
/// static skeleton cards while the first rooms load, the error or empty
/// state, then the cards; on phones and tablets pull to refresh and more
/// rooms at the end, on desktops numbered pages with ← → (U.4b c1); the
/// directory's [notice], the mobile-data notice, a failed refresh above the
/// cards, the progress line and the jump buttons.
///
/// The page loads the first rooms ([RoomFeed.open]) unless [openOnShow].
class RoomFeedView extends ConsumerStatefulWidget {
  /// Creates the view of [feed].
  const new({
    required this.feed,
    required this.keyPrefix,
    required this.empty,
    required this.hiddenNote,
    required this.onShowHidden,
    this.notice,
    this.pageSize,
    this.onPageSize,
    this.openOnShow = false,
    super.key,
  });

  /// The rooms.
  final RoomFeed feed;

  /// Prefix of the widget keys (`popular`, `area-rooms`).
  final String keyPrefix;

  /// The empty state.
  final FeedEmptyWords empty;

  /// "N rooms that cannot play here are hidden".
  final String Function(int count) hiddenNote;

  /// Shows the hidden rooms.
  final VoidCallback onShowHidden;

  /// The directory's explanation (partial directories).
  final String? notice;

  /// The desktop page size picked earlier; null uses the setting.
  final int? pageSize;

  /// Remembers a picked desktop page size.
  final ValueChanged<int>? onPageSize;

  /// Loads the first rooms when first shown.
  final bool openOnShow;

  @override
  ConsumerState<RoomFeedView> createState() => _RoomFeedViewState();
}

/// The lists' physics where there is no pull to refresh (desktop pages).
const ScrollPhysics _listPhysics = PureLiveScrollPhysics(parent: AlwaysScrollableScrollPhysics());

/// A card as it was built: the room object it was built from (a room the
/// platform answered again comes as a new object and is built again) and the
/// width its cover was measured for.
class _CachedCard {
  const new({required this.room, required this.coverWidth, required this.card});

  final LiveRoom room;
  final double? coverWidth;
  final Widget card;
}

class _RoomFeedViewState extends ConsumerState<RoomFeedView> {
  final ScrollController _scroll = createPureLiveScrollController();
  final PageFillScheduler _fillScheduler = PageFillScheduler();
  int? _pageSize;
  int? _autoCapacity;
  int? _pendingAnchor;
  int _autoFillFrom = -1;
  bool _opened = false;

  RoomFeed get _feed => widget.feed;

  /// How close to the end of the phone list (in logical pixels) the next page
  /// is asked for.
  static const double loadMoreTail = 600;

  /// The height of the phone footer's one row: a `TextButton`'s 48, which is
  /// the tallest of its states (the spinner is 20, the last page's words 14).
  static const double footerRowHeight = 48;

  /// The plain footer's height: the 12 over the row, the row, the 24 under it.
  static const double _phoneFooterSlot = 12 + footerRowHeight + 24;

  /// Whether the phone list already asked for more rooms on this approach to
  /// its end, until the end moved at least [loadMoreTail] away again.
  ///
  /// A fling's tail sends a scroll notification on every frame and the feed
  /// answers within a few frames, so without this each answered page asked
  /// for the next one at once: the list kept loading page after page just
  /// where it was gliding to a stop, and each answer rebuilt it and changed
  /// its extent there.
  bool _moreAsked = false;

  /// Whether a finger is on the list (from its notifications, see
  /// [_roomScroll]).
  bool _dragging = false;

  /// A feed change arrived while the list was gliding: the page takes it when
  /// the glide rests (see [_feedChanged]).
  bool _rebuildPending = false;

  /// The next rebuild starts the viewport and page fills: the first page, a
  /// refresh, another platform or page size, another page.
  bool _fillNext = true;

  @override
  void initState() {
    super.initState();
    _pageSize = widget.pageSize;
    _feed.addListener(_feedChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.openOnShow && !_opened) {
      _opened = true;
      final count = _firstCount;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_feed.open(count: count));
      });
    }
  }

  @override
  void didUpdateWidget(RoomFeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      oldWidget.feed.removeListener(_feedChanged);
      widget.feed.addListener(_feedChanged);
      _autoFillFrom = -1;
      _autoCapacity = null;
      _pendingAnchor = null;
      _moreAsked = false;
      _fillScheduler.reset();
      _fillNext = true;
    }
    if (widget.pageSize != null && widget.pageSize != oldWidget.pageSize) {
      _pageSize = widget.pageSize;
      if (_pageSize == autoPageSize) {
        _autoCapacity = null;
        _autoFillFrom = -1;
        _fillScheduler.reset();
      }
      _fillNext = true;
    }
  }

  @override
  void dispose() {
    _feed.removeListener(_feedChanged);
    _flushTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// How long after the list comes to rest the page takes the rooms that
  /// arrived while it moved. Long enough for the settle frame and the frame
  /// after it to stay clean; short enough that the new rooms are there before
  /// the eye looks for them.
  static const Duration _flushDelay = Duration(milliseconds: 32);

  Timer? _flushTimer;

  void _feedChanged() {
    if (!mounted) return;
    if (_gliding || _dragging) {
      // The page rebuilds every card it shows; doing that in the frames of a
      // fling's tail costs the very frames the eye is on there, which reads
      // as a hitch right where the list comes to rest. The page takes the
      // rooms once the list has rested — and not on the frame it rests on:
      // that frame is the one the eye is watching settle.
      _rebuildPending = true;
      _scheduleFlush();
      return;
    }
    _rebuild();
  }

  /// Takes the pending rooms once the list is still, a [_flushDelay] later
  /// (the timer also carries a pending page past a scroll that ends without a
  /// `ScrollEndNotification`: a `jumpTo`, a layout change, a page taken off
  /// the tree keeps none of these coming).
  void _scheduleFlush() {
    if (_flushTimer != null) return;
    _flushTimer = Timer(_flushDelay, () {
      _flushTimer = null;
      if (!mounted || !_rebuildPending) return;
      if (_gliding || _dragging) {
        _scheduleFlush();
        return;
      }
      _rebuildPending = false;
      _rebuild();
    });
  }

  /// The page takes the rooms now: the first page, a refresh, another
  /// platform, the pull. A list that is still moving takes them later.
  void _flushRebuild() {
    if (!mounted || !_rebuildPending) return;
    if (_gliding || _dragging) {
      _scheduleFlush();
      return;
    }
    _flushTimer?.cancel();
    _flushTimer = null;
    _rebuildPending = false;
    _rebuild();
  }

  void _rebuild({bool fill = false}) {
    final fills = fill || _fillNext;
    _fillNext = false;
    setState(() {});
    if (!fills) return;
    // The fills read the viewport's size, so they wait for the frame that
    // laid it out; a plain rebuild does not repeat them (a short list must
    // not answer every rebuild with another request).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fillViewport();
      _fillAutoPage();
    });
  }

  /// A fling or a wheel's glide is moving the list; a finger is not a glide
  /// (a drag's own rebuilds keep up with it).
  bool get _gliding {
    if (!_scroll.hasClients) return false;
    return _scroll.position.isScrollingNotifier.value && !_dragging;
  }

  /// The list's notifications: the next page near the phone list's end, and
  /// whether a finger or a glide is moving it.
  bool _roomScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollStartNotification) {
      // A glide (or a wheel) starting after a drag that a `jumpTo` ended with
      // no end notification: the finger is not on the list any more.
      _dragging = notification.dragDetails != null;
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null) {
        _dragging = true;
      } else if (_dragging) {
        // The finger left and the list glides on: what moves it now is a
        // fling, whose frames the page must not rebuild in.
        _dragging = false;
      }
    } else if (notification is ScrollEndNotification) {
      _dragging = false;
      _flushRebuild();
    }
    if (_desktop) return false;
    final after = notification.metrics.extentAfter;
    if (after > loadMoreTail) {
      // The end is far again: the next approach may ask once more.
      _moreAsked = false;
    } else if (!_moreAsked) {
      _moreAsked = _loadMore();
    }
    return false;
  }

  bool get _desktop => usesDesktopPages(MediaQuery.sizeOf(context).width);

  ({int size, List<int> options, bool auto}) get _sizes =>
      pageSizesOf(ref.read(storeProvider).settings, MediaQuery.sizeOf(context).width);

  /// The page size follows the window: picked "automatic" or the setting.
  bool get _autoPage => _pageSize == autoPageSize || (_pageSize == null && _sizes.auto);

  int get _currentPageSize {
    final sizes = _sizes;
    if (_autoPage) return _autoCapacity ?? sizes.size;
    return _pageSize ?? sizes.size;
  }

  int get _firstCount => _desktop ? _currentPageSize : phonePageSize;

  /// A refresh replaces the list, so the end is new: the latch starts over.
  Future<void> _refresh() {
    _moreAsked = false;
    _fillNext = true;
    return _feed.refresh(count: _firstCount);
  }

  /// A pull's refresh: "刷新失败" with the reason in the header when it
  /// failed (the banner above the cards says so too).
  Future<Object?> _pullRefresh() async {
    await _refresh();
    final error = _feed.error;
    return error == null ? null : AppRefreshFailure(describeLoadError(error));
  }

  /// Asks the feed for the phone list's next rooms; true when it was asked.
  bool _loadMore() {
    if (_desktop || !_feed.hasMore || _feed.busy || _feed.error != null) return false;
    unawaited(_feed.ensure(_feed.rooms.length + phonePageSize));
    return true;
  }

  // A list shorter than the screen cannot be scrolled to its end: ask for
  // more right away (3.x's footer needed a drag). The scroll path's latch
  // does not apply: the end is already as close as it can be.
  void _fillViewport() {
    if (_desktop || !_scroll.hasClients) return;
    if (_scroll.position.maxScrollExtent > 0) return;
    if (_feed.rooms.isEmpty) return;
    _moreAsked = _loadMore();
  }

  // Automatic pages (V02.47): keep asking until the page fills the window.
  // An `ensure` that another load is already serving returns at once, so the
  // next change tries again; [_autoFillFrom] stops a platform that says
  // "more" without new rooms from asking forever.
  void _fillAutoPage() {
    if (!_desktop || !_autoPage || !_feed.hasMore || _feed.busy || _feed.error != null) return;
    final target = _feed.page * _currentPageSize;
    if (_feed.rooms.length >= target) {
      _autoFillFrom = -1;
      return;
    }
    if (_autoFillFrom == _feed.rooms.length) return;
    _autoFillFrom = _feed.rooms.length;
    unawaited(_feed.ensure(target));
  }

  /// A measured capacity: keep the page that holds the room that led the old
  /// one and load enough for the new size.
  void _applyAutoCapacity(int capacity) {
    if (!mounted || !_autoPage || capacity <= 0) return;
    final old = _currentPageSize;
    final anchor = _pendingAnchor ?? (_feed.page - 1) * old;
    _pendingAnchor = null;
    final page = anchor ~/ capacity + 1;
    setState(() {
      _autoCapacity = capacity;
      _autoFillFrom = -1;
    });
    if (page != _feed.page && _scroll.hasClients) _scroll.jumpTo(0);
    _fillNext = true;
    unawaited(_feed.goToPage(page, size: capacity));
  }

  Future<void> _goToPage(int page) async {
    _fillNext = true;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _feed.goToPage(page, size: _currentPageSize);
  }

  /// The cards as they were built, per room and per card style: a rebuild
  /// that only adds rooms under the ones on screen answers the same widget
  /// instance, and an element handed the same widget does not build again.
  /// (Each card otherwise re-reads its providers and lays its title and
  /// chips out again — twenty or thirty cards on a tablet, on the very
  /// frame the list comes to rest on.)
  /// The cells this frame may mount, shared by the grid's cards.
  final GridCellBudget _budget = GridCellBudget();

  Map<String, _CachedCard> _cards = {};
  Object? _cardEpoch;

  Map<String, _CachedCard> _cardsFor(Object epoch) {
    if (_cardEpoch != epoch) {
      _cards = {};
      _cardEpoch = epoch;
    }
    return _cards;
  }

  Widget _cardOf(
    LiveRoom room, {
    required List<LiveRoom> rooms,
    required List<LiveRoom> playlist,
    required double? coverWidth,
    required Map<String, _CachedCard> cards,
  }) {
    final key = room.identityKey;
    final cached = cards[key];
    // A room the platform answered again (its title, its audience) comes as
    // a new object: that card is built again.
    if (cached != null && identical(cached.room, room) && cached.coverWidth == coverWidth) {
      return cached.card;
    }
    final card = RoomGridCard(
      key: ValueKey(key),
      room: room,
      sourceRooms: rooms,
      coverWidth: coverWidth,
      budget: _budget,
      // The portrait fullscreen swipes through the feed's rooms as they are
      // when the room opens (U.2b2), not the page the card was built on.
      onOpen: () {
        final current = _feed.rooms;
        final opened = current.firstWhere((other) => other.identityKey == key, orElse: () => room);
        unawaited(AppNavigator.toLiveRoomDetail(liveRoom: opened, playlist: current.isEmpty ? playlist : current));
      },
    );
    cards[key] = _CachedCard(room: room, coverWidth: coverWidth, card: card);
    return card;
  }

  /// The room indices for `findChildIndexCallback`, kept while the page it
  /// describes is unchanged: every rebuild used to allocate the map for all
  /// fetched rooms again.
  ({int revision, int page, int size, bool desktop})? _indicesFor;
  Map<Key, int>? _indices;

  Map<Key, int> _indicesOf(
    List<LiveRoom> rooms,
    ({int revision, int page, int size, bool desktop}) page,
  ) {
    final cached = _indices;
    if (cached != null && _indicesFor == page) return cached;
    final indices = <Key, int>{for (var i = 0; i < rooms.length; i++) ValueKey(rooms[i].identityKey): i};
    _indicesFor = page;
    _indices = indices;
    return indices;
  }

  void _setPageSize(int size) {
    final old = _currentPageSize;
    final same = size == autoPageSize ? _autoPage : (!_autoPage && size == old);
    if (same) return;
    // Keep the first room of the page in view (3.x).
    final first = (_feed.page - 1) * old;
    setState(() {
      _pageSize = size;
      if (size == autoPageSize) {
        _pendingAnchor = first;
        _autoCapacity = null;
        _fillScheduler.reset();
      }
      _autoFillFrom = -1;
    });
    widget.onPageSize?.call(size);
    unawaited(_goToPage(first ~/ _currentPageSize + 1));
  }

  bool _canGoNext(int pageSize) => _feed.rooms.length > _feed.page * pageSize || _feed.hasMore;

  @override
  Widget build(BuildContext context) {
    final settings = ref.read(storeProvider).settings;
    final appearance = watchCardAppearance(ref);
    final fontSizes = watchFontSizes(ref);
    final spacing = watchSetting(ref, Settings.crossAxisSpacing);
    final mainSpacing = watchSetting(ref, Settings.mainAxisSpacing);
    final showJumps = watchSetting(ref, Settings.pageShowScrollTop);
    final showSizes = watchSetting(ref, Settings.pageShowSizeSelector);
    final showGoto = watchSetting(ref, Settings.pageShowGotoButton);
    watchSetting(ref, Settings.pageDefaultSize);
    watchSetting(ref, Settings.pageSizeOptions);
    final prefix = widget.keyPrefix;
    final desktop = _desktop;
    final sizes = pageSizesOf(settings, MediaQuery.sizeOf(context).width);
    final pageSize = _currentPageSize;
    // One read per build: the getter rebuilds the visible list (a filter over
    // every fetched room, up to `maxRooms`), and the row below reads it twice.
    final shown = _feed.rooms;
    final hasContent = shown.isNotEmpty;

    final Widget body;
    if (!hasContent && (!_feed.loaded || (_feed.busy && _feed.error == null))) {
      body = KeyedSubtree(key: ValueKey('$prefix-skeleton'), child: const RoomGridSkeleton());
    } else if (!hasContent && _feed.error != null) {
      body = _status(desktop, loadErrorStatus(_feed.error!, onRetry: () => unawaited(_refresh())));
    } else if (!hasContent) {
      body = _status(desktop, _emptyStatus(desktop));
    } else {
      final rooms = desktop ? _feed.pageRooms(_feed.page, pageSize) : shown;
      // The physics come from the pull-to-refresh view on phones (3.x's
      // bounce, P02), else the app's own.
      Widget list(ScrollPhysics physics) {
        final grid = LayoutBuilder(
          builder: (context, constraints) {
            final geometry = RoomGridGeometry.ofGrid(
              context,
              ref,
              width: constraints.maxWidth,
              spacing: spacing,
              appearance: appearance,
              fontSizes: fontSizes,
            );
            if (desktop) {
              _fillScheduler.report(
                pageFillCount(
                  height: constraints.maxHeight,
                  extent: geometry.extent,
                  columns: geometry.columns,
                  spacing: mainSpacing,
                ),
                enabled: () => mounted && _autoPage,
                apply: _applyAutoCapacity,
              );
            }
            // The cards this build would hand out, kept per room and per
            // style: the ones already on screen keep their element.
            final cards = _cardsFor(
              Object.hash(appearance, fontSizes, spacing, mainSpacing, geometry.itemWidth, prefix, _feed.platform, desktop),
            );
            // A room that only moved to a new index keeps its card's element,
            // cover provider and text layout (the lookup answers its new
            // index); the list of indices itself is kept between the rebuilds
            // of one page.
            final roomIndices = _indicesOf(
              rooms,
              (revision: _feed.revision, page: _feed.page, size: pageSize, desktop: desktop),
            );
            // Back on a home tab after another one, the rooms are where
            // they were (A11.6).
            return KeepScrollPosition(
              id: '$prefix:${_feed.platform}',
              child: CustomScrollView(
                key: ValueKey('$prefix-grid'),
                controller: _scroll,
                physics: physics,
                // The next row is built before it enters the viewport, and
                // the rows a glide passes are not (gridCacheExtent).
                scrollCacheExtent: const ScrollCacheExtent.pixels(gridCacheExtent),
                semanticChildCount: rooms.length,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(roomGridPadding).withGlassBar(context),
                    sliver: SliverGrid(
                      gridDelegate: geometry.delegate(spacing: spacing, mainSpacing: mainSpacing),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _cardOf(
                          rooms[index],
                          rooms: rooms,
                          playlist: shown,
                          coverWidth: geometry.itemWidth,
                          cards: cards,
                        ),
                        findChildIndexCallback: (key) => roomIndices[key],
                        // Nothing in a card asks to be kept alive, and each
                        // card would otherwise carry the four elements that
                        // listen for it, per room, while scrolling.
                        addAutomaticKeepAlives: false,
                        childCount: rooms.length,
                      ),
                    ),
                  ),
                  if (desktop ? _hiddenNote(context) : _phoneFooter(context) case final footer?)
                    // The footer trails the last row: while the list scrolls
                    // it is out of view but still inside the cache extent, so
                    // it is built and laid out on every frame it spends
                    // there. Past the cache it keeps its slot and its
                    // children are not built. Only the plain footer has a
                    // fixed height — the hidden note's varies with its text,
                    // so a note keeps the widget itself.
                    SliverLayoutBuilder(
                      builder: (context, constraints) {
                        final offscreen = constraints.remainingCacheExtent <= 0;
                        if (offscreen && _feed.hiddenCount == 0) {
                          return const SliverToBoxAdapter(child: SizedBox(height: _phoneFooterSlot));
                        }
                        return SliverToBoxAdapter(child: footer);
                      },
                    ),
                ],
              ),
            );
          },
        );
        return Stack(
          children: [
            Positioned.fill(child: grid),
            if (showJumps)
              Positioned(
                right: 16,
                bottom: 16,
                // A layer of its own: the buttons appear and disappear near
                // the end of a glide, and a card's own repaint (an audience
                // count, a chip growing) must not take them along.
                child: RepaintBoundary(
                  child: JumpButtons(controller: _scroll, heroTag: '$prefix-${_feed.platform}'),
                ),
              ),
          ],
        );
      }

      if (desktop) {
        body = CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
              if (_feed.page > 1 && !_feed.busy) unawaited(_goToPage(_feed.page - 1));
            },
            const SingleActivator(LogicalKeyboardKey.arrowRight): () {
              if (!_feed.busy && _canGoNext(pageSize)) unawaited(_goToPage(_feed.page + 1));
            },
          },
          child: Focus(
            autofocus: true,
            child: Column(
              children: [
                Expanded(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _roomScroll,
                    child: list(_listPhysics),
                  ),
                ),
                PaginationBar(
                  page: _feed.page,
                  lastPage: _feed.hasMore ? null : _feed.lastPage(pageSize),
                  canNext: _canGoNext(pageSize),
                  busy: _feed.busy,
                  pageSize: pageSize,
                  pageSizes: showSizes ? sizes.options : null,
                  showGoto: showGoto,
                  auto: _autoPage,
                  allowAuto: true,
                  onPage: (page) => unawaited(_goToPage(page)),
                  onPageSize: _setPageSize,
                  onRefresh: () => unawaited(_refresh()),
                ),
              ],
            ),
          ),
        );
      } else {
        // 3.x's loading footer: while more rooms may come, a fling stops at
        // the end above it instead of bouncing.
        body = AppRefreshView(
          onRefresh: _pullRefresh,
          stopAtEnd: _feed.hasMore,
          builder: (context, physics) =>
              NotificationListener<ScrollNotification>(onNotification: _roomScroll, child: list(physics)),
        );
      }
    }

    return Stack(
      children: [
        Column(
          children: [
            if (widget.notice case final notice? when notice.isNotEmpty)
              StatusBanner(
                key: ValueKey('$prefix-notice'),
                kind: StatusBannerKind.info,
                text: notice,
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
              ),
            if (hasContent) const MobileDataBanner(),
            if (_feed.errorOnRefresh && _feed.error != null && hasContent)
              refreshErrorBanner(
                context,
                _feed.error!,
                key: ValueKey('${widget.keyPrefix}-refresh-error'),
                onRetry: _feed.busy ? null : () => unawaited(_refresh()),
                onClose: _feed.clearError,
              ),
            Expanded(child: body),
          ],
        ),
        // 3.x's line over the cards while a request runs. Moving indicators
        // ask for a frame each refresh (P05): they are built only while
        // their load runs, in a layer of their own so a frame repaints the
        // line, not the page.
        if (hasContent && _feed.busy)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: RepaintBoundary(
              key: ValueKey('$prefix-progress'),
              child: const LinearProgressIndicator(minHeight: 2.5),
            ),
          ),
      ],
    );
  }

  Widget _emptyStatus(bool desktop) {
    final hidden = _feed.hiddenCount;
    final empty = widget.empty;
    return AppStatusView(
      type: AppStatusType.empty,
      icon: empty.icon,
      title: empty.title,
      subtitle: hidden > 0 ? widget.hiddenNote(hidden) : empty.subtitle(desktop: desktop),
      buttonText: hidden > 0 ? i18n('popular_show_hidden') : i18n('refresh'),
      buttonIcon: hidden > 0 ? AppIcons.showHidden : null,
      onButtonPressed: hidden > 0 ? widget.onShowHidden : () => unawaited(_refresh()),
      // U.1c C1: a second action is a text button.
      secondaryButtonText: hidden > 0 ? i18n('refresh') : null,
      onSecondaryButtonPressed: hidden > 0 ? () => unawaited(_refresh()) : null,
    );
  }

  Widget _status(bool desktop, Widget status) => LayoutBuilder(
    builder: (context, constraints) {
      Widget view(ScrollPhysics physics) => SingleChildScrollView(
        key: ValueKey('${widget.keyPrefix}-status'),
        physics: physics,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight * (desktop ? 1 : 0.8)),
          child: Center(child: status),
        ),
      );
      if (desktop) return view(_listPhysics);
      return AppRefreshView(onRefresh: _pullRefresh, builder: (context, physics) => view(physics));
    },
  );

  Widget? _hiddenNote(BuildContext context) {
    final hidden = _feed.hiddenCount;
    if (hidden == 0) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(widget.hiddenNote(hidden), style: context.textStyles.t12Muted, textAlign: TextAlign.center),
          ),
          TextButton(
            key: ValueKey('${widget.keyPrefix}-show-hidden'),
            onPressed: widget.onShowHidden,
            child: Text(i18n('popular_show_hidden')),
          ),
        ],
      ),
    );
  }

  Widget _phoneFooter(BuildContext context) {
    final Widget state;
    if (_feed.error != null && !_feed.errorOnRefresh) {
      state = TextButton.icon(
        key: ValueKey('${widget.keyPrefix}-load-more-retry'),
        onPressed: () => unawaited(_feed.retry(count: _feed.rooms.length + phonePageSize)),
        icon: const Icon(AppIcons.refresh, size: 18),
        label: Text(i18n('popular_load_more_failed')),
      );
    } else if (_feed.busy && !_feed.refreshing) {
      // Only while more rooms load: a refresh shows in the header and the
      // line (P05).
      state = RepaintBoundary(
        key: ValueKey('${widget.keyPrefix}-load-more-busy'),
        child: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      );
    } else if (_feed.hasMore) {
      state = TextButton(onPressed: _loadMore, child: Text(i18n('popular_load_more')));
    } else {
      state = Text(i18n('refresh_no_more_data'), style: context.textStyles.t12Muted);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // One row of a fixed height, whichever state shows in it: the
          // "加载更多" button, the spinner and "没有更多数据" are 48, 20 and
          // 14 high. A row that shrinks at the end pulls the position back
          // by the same pixels: the grid visibly jumps when a scroll settles.
          SizedBox(
            height: footerRowHeight,
            child: Center(child: state),
          ),
          ?_hiddenNote(context),
        ],
      ),
    );
  }
}
