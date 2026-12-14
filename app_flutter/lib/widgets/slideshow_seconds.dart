import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/slideshow.dart';

/// Asks how long a slideshow rests on each picture, and stores the answer.
///
/// The settings and the slideshow itself both ask this way.
Future<void> chooseSlideshowSeconds(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final current =
      ref.read(slideshowSecondsProvider).valueOrNull ?? defaultSlideshowSeconds;

  final picked = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l10n.settingsSlideshowSeconds),
      children: [
        for (final seconds in slideshowSecondsChoices)
          ChoiceOption(
            label: NumberFormat.decimalPattern().format(seconds),
            selected: seconds == current,
            onTap: () => Navigator.of(context).pop(seconds),
          ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 16, top: 8),
            child: TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.actionCancel),
            ),
          ),
        ),
      ],
    ),
  );

  if (picked == null || !context.mounted) return;
  try {
    await ref.read(slideshowSecondsProvider.notifier).choose(picked);
  } catch (error) {
    if (!messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.settingsSlideshowNotSaved(describeError(error, l10n))),
      ),
    );
  }
}

/// One answer in a dialog that asks for one of several, the current ticked.
class ChoiceOption extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const ChoiceOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(label),
      trailing: selected ? const Icon(Icons.check) : null,
      selected: selected,
      onTap: onTap,
    );
  }
}
