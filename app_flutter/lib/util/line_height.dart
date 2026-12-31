import 'package:flutter/widgets.dart';

/// How tall one line of text in [style] is on this device.
///
/// Measured, not guessed: the font decides it, and the system's font setting
/// scales all of it. A guess that is short by a fraction of a pixel is an
/// overflow already.
double lineHeight(BuildContext context, TextStyle? style) {
  final painter = TextPainter(
    text: TextSpan(
      // Something with an ascender and a descender, so the line is as tall as
      // it ever gets.
      text: 'Ag',
      style: style,
    ),
    textScaler: MediaQuery.textScalerOf(context),
    // From the context, not a constant: Arabic and Hebrew are among the
    // languages this app is translated into.
    textDirection: Directionality.of(context),
    maxLines: 1,
  )..layout();

  final height = painter.height;
  painter.dispose();
  return height;
}
