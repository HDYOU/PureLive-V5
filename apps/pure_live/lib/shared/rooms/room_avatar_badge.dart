import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The streamer picture known for each room identity, newest non-empty first.
///
/// Stored room references (关联房间, 开播插播 presets, 定时打开) keep only the
/// platform, the room id and the name, so a list built from them alone has no
/// avatar. Callers merge what the app still knows — follows and the current
/// browse lists — through this index and hand the picture to
/// [RoomAvatarBadge].
Map<String, String> roomAvatarIndex(Iterable<LiveRoom> rooms) => {
  for (final room in rooms)
    if (room.avatar.trim().isNotEmpty) room.identityKey: room.avatar,
};

/// A streamer avatar with the platform logo in its corner.
///
/// Every surface that lists stored room identities uses this one shape
/// (关联房间's style): a round avatar, the first letter when the picture is
/// unknown, and the site's logo in a surface-coloured disc at the bottom end.
class RoomAvatarBadge extends StatelessWidget {
  /// Creates the badge for [room] at [size] × [size].
  const RoomAvatarBadge({required this.room, required this.size, this.avatarUrl, super.key});

  /// The identity whose name stands in for a missing picture.
  final LiveRoom room;

  /// The square reserved for the avatar.
  final double size;

  /// A picture the caller knows for this identity; defaults to
  /// [LiveRoom.avatar].
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final badge = size <= 28 ? 12.0 : 16.0;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        children: [
          CommonAvatar(
            avatarUrl: avatarUrl ?? room.avatar,
            fallbackName: room.nick.isEmpty ? room.roomId : room.nick,
            radius: size / 2,
          ),
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surface,
                shape: BoxShape.circle,
                border: Border.all(color: scheme.surface, width: 1.5),
              ),
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: PlatformLogo(room.platform, size: badge),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
