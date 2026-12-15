import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/shared/rooms/room_avatar_badge.dart';

void main() {
  test('roomAvatarIndex keeps the picture known for each identity', () {
    final stored = LiveRoom(platform: 'bilibili', roomId: '1', nick: 'Anchor');
    final known = LiveRoom(
      platform: 'bilibili',
      roomId: '1',
      nick: 'Anchor',
      avatar: 'https://i0.hdslb.com/bfs/live/user_img/1.jpg',
    );
    expect(roomAvatarIndex([stored]), isEmpty, reason: 'an identity-only preset has no picture');
    expect(roomAvatarIndex([stored, known])[stored.identityKey], known.avatar);
  });

  testWidgets('the badge draws the avatar slot and the site logo together', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: RoomAvatarBadge(
              room: LiveRoom(platform: 'huya', roomId: '2'),
              size: 40,
            ),
          ),
        ),
      ),
    );
    expect(find.byType(CommonAvatar), findsOneWidget);
    expect(find.byType(PlatformLogo), findsOneWidget);
    expect(find.byKey(const ValueKey('avatar-fallback')), findsOneWidget, reason: 'no picture: the first letter');
  });

  testWidgets('a caller-known picture overrides the empty stored avatar', (tester) async {
    final room = LiveRoom(platform: 'douyu', roomId: '3', nick: 'Target');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: RoomAvatarBadge(room: room, size: 28, avatarUrl: 'https://rpic.douyucdn.cn/a.jpg'),
          ),
        ),
      ),
    );
    expect(tester.widget<CommonAvatar>(find.byType(CommonAvatar)).avatarUrl, 'https://rpic.douyucdn.cn/a.jpg');
  });
}
