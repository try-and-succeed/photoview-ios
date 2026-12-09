import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import '../l10n/app_localizations.dart';
import '../state/library.dart';
import '../widgets/action_failure.dart';
import '../widgets/async_states.dart';
import '../widgets/face_grid.dart';
import '../widgets/face_move.dart';
import '../widgets/fullscreen_gallery.dart';

/// How many unnamed groups go to the server in one request.
///
/// The server checks every group it is handed on its own — some fifty
/// milliseconds each, measured against a library with 1,800 unnamed groups —
/// so all of them at once kept the screen empty for a minute and a half.
/// Portions of this size each take a quarter of a minute, and the faces of
/// the first are on screen while the rest are still being compared.
@visibleForTesting
const faceMatchPortion = 300;

/// The unnamed faces that look like one person, found by comparing every
/// unnamed group with the confirmed faces of everybody, and offered to be
/// assigned to that person.
///
/// The comparison is the server's re-identification as a dry run: a face is
/// offered only where this person wins the vote, so a face that looks more
/// like somebody else is not. Opening the screen changes nothing. All faces
/// start out ticked; tapping one leaves it out, holding it shows its photo.
/// Assigning moves the ticked faces to the person, which also confirms them.
class PersonMatchesScreen extends ConsumerStatefulWidget {
  final FaceGroup person;

  /// The person's name as shown, kept up to date by the person's page.
  final String name;

  /// Whether the person has a confirmed face. Without one there is nothing
  /// to compare with — the server never hands a face to a person it has no
  /// confirmed face of — so the screen says so instead of searching.
  final bool hasConfirmed;

  const PersonMatchesScreen({
    super.key,
    required this.person,
    required this.name,
    this.hasConfirmed = true,
  });

  @override
  ConsumerState<PersonMatchesScreen> createState() =>
      _PersonMatchesScreenState();
}

class _PersonMatchesScreenState extends ConsumerState<PersonMatchesScreen> {
  /// The account the search started on: every id on screen is its.
  String? _owner;

  /// The unnamed groups to compare, once known.
  List<String>? _candidates;

  /// How many of [_candidates] have been compared.
  int _done = 0;

  /// The faces found and not yet assigned, in the order they came.
  final List<MergeFace> _faces = [];

  /// Photos a face was offered from, assigned ones included: one face per
  /// photo, across the portions too (see [faceMatchesFrom]).
  final Set<String> _photos = {};

  /// Faces the user left out.
  final Set<String> _excluded = {};

  /// What stopped the search, until it is resumed.
  Object? _error;

  bool _searching = false;
  bool _assigning = false;

  /// Whether a photo just closed is being checked for changes made there.
  bool _checking = false;

  bool get _finished =>
      _candidates != null && _done >= _candidates!.length && _error == null;

  @override
  void initState() {
    super.initState();
    _owner = signedInAccount(ref);
    if (widget.hasConfirmed) _search();
  }

  /// Compares the portions not compared yet; picks up where a failure
  /// stopped it, so a retry does not ask about the same groups twice.
  Future<void> _search() async {
    if (_searching) return;
    setState(() {
      _searching = true;
      _error = null;
    });
    final actions = ref.read(faceActionsProvider);
    try {
      ensureStillSignedIn(ref, _owner);
      final candidates = _candidates ??= [
        for (final id in await actions.unlabeledGroupIds())
          if (id != widget.person.id) id,
      ];
      while (mounted && _done < candidates.length) {
        final portion = candidates
            .skip(_done)
            .take(faceMatchPortion)
            .toList();
        ensureStillSignedIn(ref, _owner);
        final found = await actions.matchesFor(widget.person.id, portion);
        if (!mounted) return;
        setState(() {
          _done += portion.length;
          for (final face in found) {
            if (face.mediaId.isEmpty || _photos.add(face.mediaId)) {
              _faces.add(face);
            }
          }
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  List<MergeFace> get _kept => [
    for (final face in _faces)
      if (!_excluded.contains(face.id)) face,
  ];

  void _toggle(MergeFace face) => setState(() {
    if (!_excluded.remove(face.id)) _excluded.add(face.id);
  });

  /// Moves the ticked faces to the person. They leave the list; the ones
  /// left out stay, still where they were.
  Future<void> _assign(List<MergeFace> faces) async {
    if (faces.isEmpty) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);

    setState(() => _assigning = true);
    try {
      ensureStillSignedIn(ref, _owner);
      await ref.read(faceActionsProvider).moveFaces(
        [for (final face in faces) face.id],
        widget.person.id,
      );
      final moved = {for (final face in faces) face.id};
      if (mounted) {
        setState(() => _faces.removeWhere((face) => moved.contains(face.id)));
      }
      messenger
        ..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              l10n.personMatchesAssigned(widget.name, faces.length),
            ),
          ),
        );
    } catch (error) {
      if (mounted) {
        await showActionFailure(
          context,
          ref,
          error: error,
          message: l10n.personMatchesAssignFailed,
          retry: () => _assign(faces),
        );
      }
    } finally {
      if (mounted) setState(() => _assigning = false);
    }
  }

  /// Shows the photo [face] is on, and afterwards takes out what was settled
  /// there: the gallery can assign or name the face, and assigning it here
  /// as well would undo that.
  Future<void> _openPhoto(MergeFace face) async {
    // Held while the gallery is open, so its answer is still there after.
    final faces = ref.listenManual(
      mediaFacesProvider(face.mediaId),
      (_, _) {},
    );
    try {
      await showFullscreenGallery(
        context,
        media: [
          MediaItem(
            id: face.mediaId,
            type: MediaType.photo,
            thumbnail: face.thumbnail,
          ),
        ],
        initialIndex: 0,
        showFaces: true,
      );
      if (!mounted) return;
      setState(() => _checking = true);
      final now = await ref.read(mediaFacesProvider(face.mediaId).future);
      if (!mounted) return;
      setState(() => _dropSettled(face, now));
    } catch (_) {
      // Unknown whether it was settled: left out until ticked again.
      if (mounted) setState(() => _excluded.add(face.id));
    } finally {
      faces.close();
      if (mounted) setState(() => _checking = false);
    }
  }

  /// Removes [face] unless [now], the faces on its photo, still has it
  /// unconfirmed in the same unnamed group. A group that got a name takes
  /// its other faces along: they are that person's now too.
  void _dropSettled(MergeFace face, List<PhotoFace> now) {
    final current = now.where((f) => f.id == face.id).firstOrNull;
    final sameGroup = current?.group.id == face.groupId;
    final named = (current?.group.label ?? '').isNotEmpty;
    if (sameGroup && named) {
      _faces.removeWhere((f) => f.groupId == face.groupId);
    } else if (current == null || !sameGroup || current.verified) {
      _faces.removeWhere((f) => f.id == face.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final kept = _kept;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.personMatchesTitle)),
      bottomNavigationBar: _faces.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  icon: _assigning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.person_add_alt),
                  label: Text(
                    l10n.personMatchesAssign(widget.name, kept.length),
                  ),
                  onPressed: _assigning || _checking || kept.isEmpty
                      ? null
                      : () => _assign(kept),
                ),
              ),
            ),
      body: _body(l10n),
    );
  }

  Widget _body(AppLocalizations l10n) {
    if (!widget.hasConfirmed) {
      return EmptyMessage(
        message: l10n.personMatchesNeedConfirmed(widget.name),
        icon: Icons.verified_outlined,
      );
    }
    final error = _error;
    if (error != null && _faces.isEmpty) {
      return ErrorMessage.forError(error, onRetry: _search);
    }
    if (_finished && _faces.isEmpty) {
      return EmptyMessage(
        message: l10n.personMatchesNone(widget.name),
        icon: Icons.person_search,
      );
    }

    final candidates = _candidates;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_finished && error == null) ...[
                  LinearProgressIndicator(
                    value: candidates == null || candidates.isEmpty
                        ? null
                        : _done / candidates.length,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    candidates == null
                        ? l10n.mergeUnlabeledSearching
                        : l10n.personMatchesProgress(
                            _done,
                            candidates.length,
                          ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.personMatchesSlow,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                ],
                if (error != null) ...[
                  ErrorMessage.forError(error, onRetry: _search),
                  const SizedBox(height: 8),
                ],
                if (_faces.isNotEmpty) Text(l10n.personMatchesHint(widget.name)),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 84,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
            ),
            itemCount: _faces.length,
            itemBuilder: (context, index) {
              final face = _faces[index];
              return _MatchFace(
                face: face,
                included: !_excluded.contains(face.id),
                onTap: _assigning ? null : () => _toggle(face),
                onLongPress: () => _openPhoto(face),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// One face found, faded and crossed out once it is left out.
class _MatchFace extends StatelessWidget {
  final MergeFace face;
  final bool included;
  final VoidCallback? onTap;
  final VoidCallback onLongPress;

  const _MatchFace({
    required this.face,
    required this.included,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      selected: included,
      button: true,
      label: included ? l10n.personMatchesFaceIn : l10n.mergeUnlabeledFaceOut,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: included ? 1 : 0.3,
                child: FaceThumbnail(
                  face: face.asThumbnail,
                  size: constraints.maxWidth,
                ),
              ),
              if (!included)
                Icon(
                  Icons.close,
                  size: 36,
                  color: Theme.of(context).colorScheme.error,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
