import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/widgets/media_grid.dart';

import 'support/localized_app.dart';

const _named = MediaItem(id: '1', type: MediaType.photo, title: 'beach.jpg');
const _untitled = MediaItem(id: '2', type: MediaType.photo, title: '');

/// From the opening bracket at [start] to the one closing it.
String _arguments(String source, int start) {
  var depth = 0;
  for (var i = start; i < source.length; i++) {
    if (source[i] == '(') depth++;
    if (source[i] == ')' && --depth == 0) return source.substring(start, i);
  }
  return source.substring(start);
}

void main() {
  Future<void> show(WidgetTester tester, {Set<String> picked = const {}}) =>
      tester.pumpWidget(
        ProviderScope(
          overrides: [sessionProvider.overrideWithValue(null)],
          child: localizedApp(
            home: Row(
              children: [
                for (var i = 0; i < 2; i++)
                  SizedBox.square(
                    dimension: 100,
                    child: MediaThumbnail(
                      media: const [_named, _untitled],
                      index: i,
                      selection: MediaSelection(
                        selected: picked,
                        onToggle: (_) {},
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

  testWidgets('a tile says which photo it is, and that it opens', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await show(tester);

    for (final label in ['beach.jpg', 'Untitled']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(label: label, isButton: true, hasTapAction: true),
      );
    }
    semantics.dispose();
  });

  testWidgets('and while picking, whether it is ticked', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, picked: {'1'});

    expect(
      tester.getSemantics(find.bySemanticsLabel('beach.jpg')),
      isSemantics(hasSelectedState: true, isSelected: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Untitled')),
      isSemantics(hasSelectedState: true, isSelected: false),
    );
    semantics.dispose();
  });

  test('every icon button says what it does', () {
    // An icon alone is read out as "button". Checked in the source, since a
    // new screen would not be in any list of screens to pump.
    final silent = <String>[];
    final button = RegExp(r'\bIconButton(\.\w+)?\(');
    for (final file
        in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in button.allMatches(source)) {
        if (_arguments(source, match.end - 1).contains('tooltip:')) continue;
        final line = '\n'.allMatches(source.substring(0, match.start)).length;
        silent.add('${file.path}:${line + 1}');
      }
    }
    expect(silent, isEmpty);
  });
}
