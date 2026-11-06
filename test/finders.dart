import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Find a message matching [text] (excluding space reserved for the bubble
/// footer).
Finder findMessage(String text) => find.byWidgetPredicate(
  (widget) =>
      widget is Text &&
      (widget.data ??
              widget.textSpan?.toPlainText(includePlaceholders: false)) ==
          text,
  description: 'message "$text"',
);
