import 'package:flutter/material.dart';

/// App bar title for a chat or our own profile.
final class AvatarTitle extends StatelessWidget {
  final Widget avatar;
  final String title;
  final String? subtitle;
  final void Function() onTap;

  const AvatarTitle({
    super.key,
    required this.avatar,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Row(
        children: [
          if (MediaQuery.sizeOf(context).width > 150)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: avatar,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                if (subtitle case final subtitle?)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
