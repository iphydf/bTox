import 'package:flutter/material.dart';

/// Let the system handle swipes starting in system gesture insets: horizontal
/// swipes at the sides (like Android back) and any swipe at the bottom (like
/// home or app switching). Without this, the app would see the swipe begin and
/// scroll slightly before the system takes over. Taps in those areas and
/// vertical drags at the sides still reach the app.
Widget leaveSystemSwipes(BuildContext context, Widget? child) {
  final insets = MediaQuery.systemGestureInsetsOf(context);
  Widget zone({bool vertical = false}) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    onHorizontalDragStart: (_) {},
    onVerticalDragStart: vertical ? (_) {} : null,
  );
  return Stack(
    children: [
      ?child,
      if (insets.left > 0)
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: insets.left,
          child: zone(),
        ),
      if (insets.right > 0)
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: insets.right,
          child: zone(),
        ),
      if (insets.bottom > 0)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: insets.bottom,
          child: zone(vertical: true),
        ),
    ],
  );
}
