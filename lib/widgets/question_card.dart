import 'package:flutter/material.dart';

/// Card for something the user can accept or decline.
final class QuestionCard extends StatelessWidget {
  final Widget avatar;
  final String title;
  final Widget? body;
  final List<Widget> actions;

  const QuestionCard({
    super.key,
    required this.avatar,
    required this.title,
    this.body,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(leading: avatar, title: Text(title), subtitle: body),
          if (actions.isNotEmpty)
            OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: actions,
            ),
        ],
      ),
    ),
  );
}
