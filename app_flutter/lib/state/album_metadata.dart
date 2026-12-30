import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/capabilities.dart';
import '../api/client.dart';
import 'auth.dart';
import 'capabilities.dart';
import 'library.dart';
import 'timeline.dart';

/// Reading the date taken and the EXIF data of an album's files again, on a
/// server with [Capability.refreshAlbumMetadata].
///
/// The state is the albums of the current server whose metadata is being read
/// right now. The server answers only once it has been through every file —
/// minutes for a large album — so the action stays locked for that album
/// until then, even when the user leaves the album and comes back: a second
/// request would run all the same and cost the same time again.
///
/// Not auto-disposed, so a request outlives the screen it was started on and
/// still reloads what it changed when it ends.
class AlbumMetadataNotifier extends Notifier<Set<String>> {
  /// The account the albums in the state belong to. Album ids are only unique
  /// per server, so a sign-in elsewhere starts from an empty set.
  String? _serverId;

  @override
  Set<String> build() {
    _serverId = ref.watch(sessionProvider)?.serverId;
    return const {};
  }

  /// Reads [albumId]'s metadata again and returns what the server counted.
  ///
  /// Throws what the request threw, and [StateError] when a request for this
  /// album is still running — the screen locks the action, so that only
  /// happens to a tap that came in before the lock showed.
  ///
  /// Never retried: see `PhotoviewClient._mutate`.
  Future<MetadataRefresh> refresh(String albumId) async {
    if (state.contains(albumId)) {
      throw StateError('Metadata of album $albumId is being read already');
    }

    final serverId = _serverId;
    state = {...state, albumId};
    try {
      final result = await ref.guardedRead(
        (c) => c.refreshAlbumMetadata(albumId),
      );

      // Only for the account it was asked on: after a sign-in elsewhere, the
      // providers below hold another server's albums.
      if (_serverId == serverId) _changed(albumId);
      return result;
    } on UnsupportedFieldException catch (failure) {
      // The cache said this server has it, and it does not — a server rolled
      // back, most likely. Recorded so the action is no longer offered.
      if (serverId != null) {
        await ref.read(capabilityDowngradeProvider)(serverId, failure);
      }
      rethrow;
    } finally {
      if (_serverId == serverId) {
        state = {...state}..remove(albumId);
      }
    }
  }

  /// The dates decide the order of the album and of the timeline, and the
  /// EXIF data are in a photo's details: all of that is read again. The
  /// thumbnails are not — their URLs stay the same, and so do they.
  ///
  /// Unlike after a scan, the timeline is reloaded too. A scan ends at no
  /// moment the user chose; this one they are waiting for, and photos whose
  /// date changed may have moved to another day.
  void _changed(String albumId) {
    ref.invalidate(albumProvider(albumId));
    ref.invalidate(timelineProvider);
    ref.invalidate(mediaDetailsProvider);
    ref.invalidate(personPhotosProvider);
    ref.invalidate(clusterMediaProvider);
  }
}

final albumMetadataProvider =
    NotifierProvider<AlbumMetadataNotifier, Set<String>>(
      AlbumMetadataNotifier.new,
    );
