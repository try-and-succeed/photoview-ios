import '../util/wall_clock.dart';
import '../util/word_filter.dart';

enum MediaType { photo, video }

/// The server's `MediaType` enum spells its values `Photo` and `Video`, not
/// the SCREAMING_CASE that GraphQL enums usually use. Matched case-insensitively
/// so either spelling works.
MediaType _mediaTypeFrom(String? raw) =>
    raw?.toLowerCase() == 'video' ? MediaType.video : MediaType.photo;

int _asInt(Object? v) => (v as num?)?.toInt() ?? 0;

double? _asDouble(Object? v) => (v as num?)?.toDouble();

class Thumbnail {
  final String url;
  final int width;
  final int height;

  const Thumbnail({required this.url, this.width = 0, this.height = 0});

  factory Thumbnail.fromJson(Map<String, dynamic> json) => Thumbnail(
    url: json['url'] as String,
    width: _asInt(json['width']),
    height: _asInt(json['height']),
  );

  double get aspectRatio => height == 0 ? 1 : width / height;
}

class MediaItem {
  final String id;
  final MediaType type;

  /// Usually the file name. Needed wherever media is listed as text rather
  /// than as a picture, which is how large result sets are shown.
  final String title;
  final String? blurhash;
  final Thumbnail? thumbnail;
  final bool favorite;

  const MediaItem({
    required this.id,
    required this.type,
    this.title = '',
    this.blurhash,
    this.thumbnail,
    this.favorite = false,
  });

  factory MediaItem.fromJson(Map<String, dynamic> json) {
    final thumb = json['thumbnail'] as Map<String, dynamic>?;
    return MediaItem(
      id: json['id'].toString(),
      type: _mediaTypeFrom(json['type'] as String?),
      title: json['title'] as String? ?? '',
      blurhash: json['blurhash'] as String?,
      thumbnail: thumb == null ? null : Thumbnail.fromJson(thumb),
      favorite: json['favorite'] as bool? ?? false,
    );
  }

  MediaItem copyWith({Thumbnail? thumbnail, bool? favorite}) => MediaItem(
    id: id,
    type: type,
    title: title,
    blurhash: blurhash,
    thumbnail: thumbnail ?? this.thumbnail,
    favorite: favorite ?? this.favorite,
  );
}

class AlbumItem {
  final String id;
  final String title;
  final String? thumbnailUrl;
  final String? blurhash;

  const AlbumItem({
    required this.id,
    required this.title,
    this.thumbnailUrl,
    this.blurhash,
  });

  factory AlbumItem.fromJson(Map<String, dynamic> json) {
    final cover = json['thumbnail'] as Map<String, dynamic>?;
    final coverThumb = cover?['thumbnail'] as Map<String, dynamic>?;
    return AlbumItem(
      id: json['id'].toString(),
      title: json['title'] as String? ?? '',
      thumbnailUrl: coverThumb?['url'] as String?,
      blurhash: cover?['blurhash'] as String?,
    );
  }
}

class TimelineMedia {
  final MediaItem media;
  final DateTime date;
  final String albumId;
  final String albumTitle;

  const TimelineMedia({
    required this.media,
    required this.date,
    required this.albumId,
    required this.albumTitle,
  });

  factory TimelineMedia.fromJson(Map<String, dynamic> json) {
    final album = json['album'] as Map<String, dynamic>? ?? const {};
    return TimelineMedia(
      media: MediaItem.fromJson(json),
      // The camera's clock, not an instant: see parseWallClock.
      date: parseWallClock(json['date'] as String) ?? DateTime(0),
      albumId: album['id']?.toString() ?? '',
      albumTitle: album['title'] as String? ?? '',
    );
  }
}

/// A run of consecutive timeline media sharing the same album and calendar day.
class TimelineGroup {
  final String albumId;
  final String albumTitle;
  final DateTime day;
  final List<MediaItem> media;

  const TimelineGroup({
    required this.albumId,
    required this.albumTitle,
    required this.day,
    required this.media,
  });
}

class FaceRectangle {
  final double minX;
  final double maxX;
  final double minY;
  final double maxY;

  const FaceRectangle({
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
  });

  factory FaceRectangle.fromJson(Map<String, dynamic> json) => FaceRectangle(
    minX: _asDouble(json['minX']) ?? 0,
    maxX: _asDouble(json['maxX']) ?? 1,
    minY: _asDouble(json['minY']) ?? 0,
    maxY: _asDouble(json['maxY']) ?? 1,
  );

  double get centerX => (minX + maxX) / 2;
  double get centerY => (minY + maxY) / 2;
  double get width => maxX - minX;
  double get height => maxY - minY;
}

class FaceGroup {
  final String id;
  final String? label;
  final int imageFaceCount;
  final FaceRectangle? rectangle;
  final Thumbnail? thumbnail;

  /// Every face of this person has been confirmed by someone. Null where the
  /// list was not asked — a server that does not know about confirming, or a
  /// group that came from anywhere but the people list.
  final bool? allVerified;

  const FaceGroup({
    required this.id,
    this.label,
    this.imageFaceCount = 0,
    this.rectangle,
    this.thumbnail,
    this.allVerified,
  });

  factory FaceGroup.fromJson(Map<String, dynamic> json) {
    final faces = json['imageFaces'] as List<dynamic>? ?? const [];
    final first = faces.isEmpty ? null : faces.first as Map<String, dynamic>;
    final rect = first?['rectangle'] as Map<String, dynamic>?;
    final media = first?['media'] as Map<String, dynamic>?;
    final thumb = media?['thumbnail'] as Map<String, dynamic>?;
    final unverified = json['unverifiedFaces'] as List<dynamic>?;

    return FaceGroup(
      id: json['id'].toString(),
      label: json['label'] as String?,
      imageFaceCount: _asInt(json['imageFaceCount']),
      rectangle: rect == null ? null : FaceRectangle.fromJson(rect),
      thumbnail: thumb == null ? null : Thumbnail.fromJson(thumb),
      // A group with no faces at all has nothing confirmed either.
      allVerified: unverified == null
          ? null
          : unverified.isEmpty && faces.isNotEmpty,
    );
  }
}

/// One photo of a person, with the detections that put it there.
///
/// The server files a person's photos as `imageFace` rows, and it is those
/// ids — not the media ids — that `moveImageFaces` and `detachImageFaces`
/// take. A photo the detector found the same person in twice has two of them,
/// so this is a list: the tile means "this photo's faces **in this group**",
/// and all of them travel together.
class PersonPhoto {
  final MediaItem media;
  final List<String> faceIds;

  /// Every face behind this tile has been confirmed by a person. False on a
  /// server that does not know about confirming.
  final bool verified;

  /// At least one face behind this tile has been confirmed, which is enough
  /// to compare other faces with.
  final bool anyVerified;

  /// At least one face behind this tile was placed or checked by an automatic
  /// run and is waiting to be looked at.
  final bool needsReview;

  const PersonPhoto({
    required this.media,
    required this.faceIds,
    this.verified = false,
    bool? anyVerified,
    this.needsReview = false,
  }) : anyVerified = anyVerified ?? verified;
}

/// One face the detector found on a photo, and the person it is filed under.
///
/// A photo belongs to a person only through a face: with three faces found on
/// it, it shows under three people. This is what lets the gallery say who is
/// on a photo, and which rectangle is whose.
class PhotoFace {
  final String id;
  final FaceRectangle rectangle;

  /// The group the face is filed under, without a thumbnail of its own.
  final FaceGroup group;

  /// Confirmed by a person, so no automatic run moves it any more. False on
  /// a server that does not know about confirming.
  final bool verified;

  /// Placed or checked by an automatic run and not yet looked at.
  final bool needsReview;

  const PhotoFace({
    required this.id,
    required this.rectangle,
    required this.group,
    this.verified = false,
    this.needsReview = false,
  });

  factory PhotoFace.fromJson(Map<String, dynamic> json) {
    final group = json['faceGroup'] as Map<String, dynamic>? ?? const {};

    return PhotoFace(
      id: json['id'].toString(),
      rectangle: FaceRectangle.fromJson(
        json['rectangle'] as Map<String, dynamic>? ?? const {},
      ),
      group: FaceGroup(
        id: group['id']?.toString() ?? '',
        label: group['label'] as String?,
        imageFaceCount: _asInt(group['imageFaceCount']),
      ),
      verified: json['verified'] == true,
      needsReview: json['needsReview'] == true,
    );
  }
}

/// What a re-identification did, or would do when it was only a dry run.
///
/// The server compares the unconfirmed faces of a person with the confirmed
/// faces of everybody; the counts say how that came out.
class ReclassifyResult {
  /// Unconfirmed faces looked at.
  final int checked;

  /// Stayed with the person.
  final int kept;

  /// Went, or would go, to another person.
  final int moved;

  /// Close to no confirmed face; each becomes a person of its own.
  final int unmatched;

  /// Would have gone to someone already on that photo, so they stay.
  final int conflicts;

  /// Confirmed faces used to compare with.
  final int verifiedSamples;

  /// The faces that changed person, or would change.
  final List<FaceReassignment> changes;

  const ReclassifyResult({
    this.checked = 0,
    this.kept = 0,
    this.moved = 0,
    this.unmatched = 0,
    this.conflicts = 0,
    this.verifiedSamples = 0,
    this.changes = const [],
  });

  factory ReclassifyResult.fromJson(Map<String, dynamic> json) =>
      ReclassifyResult(
        checked: _asInt(json['checked']),
        kept: _asInt(json['kept']),
        moved: _asInt(json['moved']),
        unmatched: _asInt(json['unmatched']),
        conflicts: _asInt(json['conflicts']),
        verifiedSamples: _asInt(json['verifiedSamples']),
        changes: (json['changes'] as List<dynamic>? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(FaceReassignment.fromJson)
            .toList(),
      );

  /// How many faces go to each other person, most first — the people a
  /// dry run would hand faces to. Faces without a match are not in it: in a
  /// dry run their new person does not exist yet.
  List<({FaceGroup person, int count})> get destinations {
    final counts = <String, ({FaceGroup person, int count})>{};
    for (final change in changes) {
      final to = change.to;
      if (to == null || to.id == change.from.id) continue;
      final before = counts[to.id];
      counts[to.id] = (person: to, count: (before?.count ?? 0) + 1);
    }
    return counts.values.toList()..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : a.person.id.compareTo(b.person.id);
    });
  }
}

/// One face a re-identification moved, or would move.
class FaceReassignment {
  final String faceId;
  final FaceGroup from;

  /// Null in a dry run for a face without a match.
  final FaceGroup? to;

  const FaceReassignment({required this.faceId, required this.from, this.to});

  factory FaceReassignment.fromJson(Map<String, dynamic> json) {
    FaceGroup? group(Object? raw) => raw is Map<String, dynamic>
        ? FaceGroup(
            id: raw['id']?.toString() ?? '',
            label: raw['label'] as String?,
            imageFaceCount: _asInt(raw['imageFaceCount']),
          )
        : null;

    final face = json['imageFace'] as Map<String, dynamic>? ?? const {};
    return FaceReassignment(
      faceId: face['id']?.toString() ?? '',
      from: group(json['from']) ?? const FaceGroup(id: ''),
      to: group(json['to']),
    );
  }
}

/// One face in a proposal to merge unnamed groups.
class MergeFace {
  final String id;

  /// The group it is in now.
  final String groupId;

  final FaceRectangle rectangle;
  final String mediaId;
  final Thumbnail? thumbnail;

  const MergeFace({
    required this.id,
    required this.groupId,
    required this.rectangle,
    required this.mediaId,
    this.thumbnail,
  });

  factory MergeFace.fromJson(Map<String, dynamic> json) {
    final group = json['faceGroup'] as Map<String, dynamic>? ?? const {};
    final media = json['media'] as Map<String, dynamic>? ?? const {};
    final thumb = media['thumbnail'] as Map<String, dynamic>?;
    return MergeFace(
      id: json['id'].toString(),
      groupId: group['id']?.toString() ?? '',
      rectangle: FaceRectangle.fromJson(
        json['rectangle'] as Map<String, dynamic>? ?? const {},
      ),
      mediaId: media['id']?.toString() ?? '',
      thumbnail: thumb == null ? null : Thumbnail.fromJson(thumb),
    );
  }

  /// As a group of one, for [FaceThumbnail] to crop.
  FaceGroup get asThumbnail =>
      FaceGroup(id: groupId, rectangle: rectangle, thumbnail: thumbnail);
}

/// The faces of a dry-run re-identification (see `faceMatchesMutation`) that
/// would go to [personId], each as a [MergeFace] in the group it is in now.
///
/// One face per photo: the server keeps a face away from a person already on
/// its photo, but it is asked in portions, and two faces of one photo in
/// different portions could both be offered.
List<MergeFace> faceMatchesFrom(Map<String, dynamic>? json, String personId) {
  final faces = <MergeFace>[];
  final photos = <String>{};
  for (final change in json?['changes'] as List<dynamic>? ?? const []) {
    if (change is! Map<String, dynamic>) continue;
    final to = change['to'] as Map<String, dynamic>?;
    if (to?['id']?.toString() != personId) continue;
    final from = change['from'] as Map<String, dynamic>? ?? const {};
    final raw = change['imageFace'] as Map<String, dynamic>? ?? const {};
    final face = MergeFace.fromJson({
      ...raw,
      'faceGroup': {'id': from['id']},
    });
    if (face.mediaId.isNotEmpty && !photos.add(face.mediaId)) continue;
    faces.add(face);
  }
  return faces;
}

/// The server's proposal to join unnamed groups whose faces look alike:
/// [sourceGroupIds] go into [destinationId].
///
/// Proposals of one answer never share a group, so taking one leaves the
/// others as they were.
class MergeProposal {
  final String destinationId;
  final List<String> sourceGroupIds;

  /// Every face of the proposal, from the destination and the sources.
  final List<MergeFace> faces;

  const MergeProposal({
    required this.destinationId,
    required this.sourceGroupIds,
    required this.faces,
  });

  factory MergeProposal.fromJson(Map<String, dynamic> json) {
    final destination =
        json['destination'] as Map<String, dynamic>? ?? const {};
    return MergeProposal(
      destinationId: destination['id']?.toString() ?? '',
      sourceGroupIds: [
        for (final id in json['sourceFaceGroupIDs'] as List<dynamic>? ?? [])
          id.toString(),
      ],
      faces: (json['imageFaces'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(MergeFace.fromJson)
          .toList(),
    );
  }

  /// Every group the proposal touches, the destination first.
  List<String> get groupIds => [
    destinationId,
    for (final id in sourceGroupIds)
      if (id != destinationId) id,
  ];

  /// The proposal's groups as one sorted key, for remembering a rejection:
  /// the same groups proposed again make the same key, and a proposal that
  /// has gained or lost a group is a new one.
  String get signature => ([...groupIds]..sort()).join(',');

  /// How many of the proposal's faces are in [groupId].
  int facesIn(String groupId) =>
      faces.where((f) => f.groupId == groupId).length;

  /// What to send to merge only [kept] of the proposal's groups: the
  /// destination if it is kept, else the kept group with the most faces (the
  /// first of them in the proposal's order on a tie), and the others as
  /// sources — with the faces of all of them, to flag for review afterwards.
  /// Null when fewer than two groups are kept — nothing to merge.
  ProposalMerge? mergeOf(Set<String> kept) {
    final groups = [
      for (final id in groupIds)
        if (kept.contains(id)) id,
    ];
    if (groups.length < 2) return null;

    var destination = groups.first;
    if (destination != destinationId) {
      for (final id in groups) {
        if (facesIn(id) > facesIn(destination)) destination = id;
      }
    }
    return (
      destination: destination,
      sources: [
        for (final id in groups)
          if (id != destination) id,
      ],
      faceIds: [
        for (final face in faces)
          if (kept.contains(face.groupId)) face.id,
      ],
    );
  }
}

/// One merge as sent: [sources] into [destination], and the [faceIds] of
/// all of them.
typedef ProposalMerge = ({
  String destination,
  List<String> sources,
  List<String> faceIds,
});

/// Where a photo was taken, as the server reports it.
///
/// Its own type rather than two loose numbers: half a position is no
/// position, and the two are only ever read together.
class MediaCoordinates {
  final double latitude;
  final double longitude;

  const MediaCoordinates({required this.latitude, required this.longitude});

  /// Reads a position, or null if there is not a whole and possible one.
  ///
  /// The range is checked because nothing upstream checks it: the numbers come
  /// from a photo's own metadata, and a file with a broken GPS block can carry
  /// a latitude of 91. Shown as a position it would read as a place on earth,
  /// which it is not — better no row than a wrong one.
  static MediaCoordinates? fromJson(Map<String, dynamic>? json) {
    final latitude = _asDouble(json?['latitude']);
    final longitude = _asDouble(json?['longitude']);
    if (latitude == null || longitude == null) return null;
    if (latitude.abs() > 90 || longitude.abs() > 180) return null;

    return MediaCoordinates(latitude: latitude, longitude: longitude);
  }
}

class MediaExif {
  final String? camera;
  final String? maker;
  final String? lens;
  final String? dateShot;
  final double? exposure;
  final double? aperture;
  final int? iso;
  final double? focalLength;
  final double? flash;
  final int? exposureProgram;

  /// Null for a photo the camera did not place, which is most of them on a
  /// camera without GPS.
  final MediaCoordinates? coordinates;

  const MediaExif({
    this.camera,
    this.maker,
    this.lens,
    this.dateShot,
    this.exposure,
    this.aperture,
    this.iso,
    this.focalLength,
    this.flash,
    this.exposureProgram,
    this.coordinates,
  });

  factory MediaExif.fromJson(Map<String, dynamic> json) => MediaExif(
    camera: json['camera'] as String?,
    maker: json['maker'] as String?,
    lens: json['lens'] as String?,
    dateShot: json['dateShot'] as String?,
    exposure: _asDouble(json['exposure']),
    aperture: _asDouble(json['aperture']),
    iso: (json['iso'] as num?)?.toInt(),
    focalLength: _asDouble(json['focalLength']),
    flash: _asDouble(json['flash']),
    exposureProgram: (json['exposureProgram'] as num?)?.toInt(),
    coordinates: MediaCoordinates.fromJson(
      json['coordinates'] as Map<String, dynamic>?,
    ),
  );
}

class MediaShare {
  final String id;
  final String token;

  const MediaShare({required this.id, required this.token});

  factory MediaShare.fromJson(Map<String, dynamic> json) =>
      MediaShare(id: json['id'].toString(), token: json['token'] as String);
}

class MediaDownload {
  final String title;
  final String url;
  final int width;
  final int height;
  final int fileSize;

  const MediaDownload({
    required this.title,
    required this.url,
    required this.width,
    required this.height,
    required this.fileSize,
  });

  factory MediaDownload.fromJson(Map<String, dynamic> json) {
    final media = json['mediaUrl'] as Map<String, dynamic>? ?? const {};
    return MediaDownload(
      title: json['title'] as String? ?? '',
      url: media['url'] as String? ?? '',
      width: _asInt(media['width']),
      height: _asInt(media['height']),
      fileSize: _asInt(media['fileSize']),
    );
  }
}

/// Where a photo sits in the library: its album, and the albums above it.
///
/// The server's `path` is the ancestors only, nearest parent first, and it
/// stops at the highest album the user owns — a shared album does not disclose
/// the folders above it. [crumbs] puts that the way it reads, root first and
/// ending in the album the photo is in.
class MediaAlbum {
  final String id;
  final String title;
  final List<AlbumRef> ancestors;

  const MediaAlbum({
    required this.id,
    required this.title,
    this.ancestors = const [],
  });

  List<AlbumRef> get crumbs => [
    ...ancestors.reversed,
    AlbumRef(id: id, title: title),
  ];

  factory MediaAlbum.fromJson(Map<String, dynamic> json) => MediaAlbum(
    id: json['id'].toString(),
    title: json['title'] as String? ?? '',
    ancestors: (json['path'] as List<dynamic>? ?? const [])
        .map((e) => AlbumRef.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// An album named only well enough to show it and open it.
class AlbumRef {
  final String id;
  final String title;

  const AlbumRef({required this.id, required this.title});

  factory AlbumRef.fromJson(Map<String, dynamic> json) => AlbumRef(
    id: json['id'].toString(),
    title: json['title'] as String? ?? '',
  );
}

class MediaDetails {
  final MediaItem media;
  final String title;
  final String? videoWebUrl;

  /// Null when the server did not send one — an older server, or a share link
  /// that resolves the media without its album.
  final MediaAlbum? album;

  /// The largest rendition a screen can display. For a JPEG this is the
  /// original file itself — measured: same URL and size as the "Original"
  /// download — so it can be large. Only asked for here, one item at a time,
  /// rather than in the grid queries that fetch hundreds of items at once.
  final Thumbnail? highRes;
  final MediaExif? exif;
  final List<MediaShare> shares;
  final List<MediaDownload> downloads;

  const MediaDetails({
    required this.media,
    required this.title,
    this.album,
    this.videoWebUrl,
    this.highRes,
    this.exif,
    this.shares = const [],
    this.downloads = const [],
  });

  factory MediaDetails.fromJson(Map<String, dynamic> json) {
    final album = json['album'] as Map<String, dynamic>?;
    final exif = json['exif'] as Map<String, dynamic>?;
    final videoWeb = json['videoWeb'] as Map<String, dynamic>?;
    final highRes = json['highRes'] as Map<String, dynamic>?;
    final downloads = (json['downloads'] as List<dynamic>? ?? const [])
        .map((e) => MediaDownload.fromJson(e as Map<String, dynamic>))
        .toList();

    // Largest file first, matching the iOS ordering.
    downloads.sort((a, b) => b.fileSize.compareTo(a.fileSize));

    return MediaDetails(
      media: MediaItem.fromJson(json),
      title: json['title'] as String? ?? '',
      album: album == null ? null : MediaAlbum.fromJson(album),
      videoWebUrl: videoWeb?['url'] as String?,
      highRes: highRes == null || highRes['url'] == null
          ? null
          : Thumbnail.fromJson(highRes),
      exif: exif == null ? null : MediaExif.fromJson(exif),
      shares: (json['shares'] as List<dynamic>? ?? const [])
          .map((e) => MediaShare.fromJson(e as Map<String, dynamic>))
          .toList(),
      downloads: downloads,
    );
  }
}

/// What the scanner is doing with one album.
///
/// The server has exactly two states. [unknown] is the app's own, for a value
/// added to the enum later — an unrecognised status must render as "busy",
/// not crash the screen.
enum ScannerJobStatus { running, queued, unknown }

/// One album in the scanner queue.
class ScannerJob {
  final String albumId;
  final String albumTitle;
  final ScannerJobStatus status;

  const ScannerJob({
    required this.albumId,
    required this.albumTitle,
    required this.status,
  });

  factory ScannerJob.fromJson(Map<String, dynamic> json) {
    final album = json['album'] as Map<String, dynamic>? ?? const {};

    return ScannerJob(
      albumId: album['id']?.toString() ?? '',
      albumTitle: album['title'] as String? ?? '',
      status: switch ((json['status'] as String?)?.toUpperCase()) {
        'RUNNING' => ScannerJobStatus.running,
        'QUEUED' => ScannerJobStatus.queued,
        _ => ScannerJobStatus.unknown,
      },
    );
  }
}

/// The scanner's queue: the jobs listed, and how many run and wait.
///
/// A server with `Capability.scannerQueueCounts` lists only the running jobs
/// and the first queued ones and counts the rest; an older one lists every
/// job, and the counts are taken from the list.
class ScannerQueue {
  final List<ScannerJob> jobs;
  final int running;

  /// Every waiting job, those beyond the list included.
  final int queued;

  const ScannerQueue({
    required this.jobs,
    required this.running,
    required this.queued,
  });

  static const empty = ScannerQueue(jobs: [], running: 0, queued: 0);

  /// From an older server's list of every job. A status the app does not know
  /// counts as waiting, as the queue's own icon draws it.
  factory ScannerQueue.listed(List<ScannerJob> jobs) {
    final running = jobs
        .where((j) => j.status == ScannerJobStatus.running)
        .length;
    return ScannerQueue(
      jobs: jobs,
      running: running,
      queued: jobs.length - running,
    );
  }

  factory ScannerQueue.fromJson(Map<String, dynamic> json) {
    final jobs = (json['jobs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ScannerJob.fromJson)
        .toList();
    final listed = ScannerQueue.listed(jobs);

    // Never fewer than listed: a count that lags the list by a poll must not
    // claim the scanner is idle while it shows jobs.
    final running = json['runningCount'] as int? ?? 0;
    final queued = json['queuedCount'] as int? ?? 0;
    return ScannerQueue(
      jobs: jobs,
      running: running < listed.running ? listed.running : running,
      queued: queued < listed.queued ? listed.queued : queued,
    );
  }
}

/// The server-side user preferences the app reads.
///
/// [language] is carried even though the app never shows it: the mutation that
/// writes preferences replaces the whole record, so anything not sent back is
/// erased. Holding it here is what lets a write preserve it.
class UserPreferences {
  final String? language;

  /// Null when unset, in which case the app falls back to its own default.
  /// Zero means unlimited.
  final int? searchResultLimit;

  /// Whether the web interface shows its album tree sidebar.
  ///
  /// The app never acts on this — it is a statement about a browser window.
  /// It is read and written back for the same reason as [language]: so that
  /// saving the search limit here does not silently switch it off over there.
  /// Null both when the server has no such field and when it is simply unset;
  /// the two are told apart by [Capability.albumTreePreference], not here.
  final bool? showAlbumTree;

  const UserPreferences({
    this.language,
    this.searchResultLimit,
    this.showAlbumTree,
  });

  factory UserPreferences.fromJson(Map<String, dynamic> json) =>
      UserPreferences(
        language: json['language'] as String?,
        searchResultLimit: json['searchResultLimit'] as int?,
        showAlbumTree: json['showAlbumTree'] as bool?,
      );
}

class SearchResults {
  final String query;
  final List<AlbumItem> albums;
  final List<MediaItem> media;

  const SearchResults({
    required this.query,
    this.albums = const [],
    this.media = const [],
  });

  factory SearchResults.fromJson(Map<String, dynamic> json) => SearchResults(
    query: json['query'] as String? ?? '',
    albums: (json['albums'] as List<dynamic>? ?? const [])
        .map((e) => AlbumItem.fromJson(e as Map<String, dynamic>))
        .toList(),
    media: (json['media'] as List<dynamic>? ?? const [])
        .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// The answer to a search for several words (see `wordSearchQuery`): the
/// photos of the `phrase` half, and the albums of the `word` half that hold
/// every one of [words] in their title or path, in the server's order.
///
/// [limitAlbums] is what the caller would have sent the server: null for its
/// default of ten, zero or less for no limit. It is applied here, after the
/// filtering, because the server was asked for all the candidates.
SearchResults wordSearchResults({
  required String query,
  required List<String> words,
  required Map<String, dynamic> data,
  required int? limitAlbums,
}) {
  final phrase = data['phrase'] as Map<String, dynamic>?;
  final word = data['word'] as Map<String, dynamic>?;
  final limit = limitAlbums ?? 10;

  final albums = <AlbumItem>[];
  for (final raw in word?['albums'] as List<dynamic>? ?? const []) {
    if (limit > 0 && albums.length >= limit) break;
    final json = raw as Map<String, dynamic>;
    final album = AlbumItem.fromJson(json);
    if (matchesAllWords(words, [album.title, json['filePath'] as String?])) {
      albums.add(album);
    }
  }

  return SearchResults(
    query: query,
    albums: albums,
    media: (phrase?['media'] as List<dynamic>? ?? const [])
        .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// An album a search found, with where it lies on the server.
class FoundAlbum {
  final String id;
  final String title;
  final String path;

  const FoundAlbum({required this.id, required this.title, this.path = ''});

  factory FoundAlbum.fromJson(Map<String, dynamic> json) => FoundAlbum(
    id: json['id'].toString(),
    title: json['title'] as String? ?? '',
    path: json['filePath'] as String? ?? '',
  );
}

/// One page of an album, as playing it needs it.
class PlaylistPage {
  final List<MediaItem> media;
  final List<AlbumRef> subAlbums;

  const PlaylistPage({this.media = const [], this.subAlbums = const []});

  factory PlaylistPage.fromJson(Map<String, dynamic> json) => PlaylistPage(
    media: [
      for (final raw in json['media'] as List<dynamic>? ?? const [])
        MediaItem.fromJson(raw as Map<String, dynamic>),
    ],
    subAlbums: [
      for (final raw in json['subAlbums'] as List<dynamic>? ?? const [])
        AlbumRef.fromJson(raw as Map<String, dynamic>),
    ],
  );
}

/// One geotagged photo pin, decoded from the server's GeoJSON FeatureCollection.
class PlacesMarker {
  final String mediaId;
  final String mediaTitle;
  final Thumbnail thumbnail;
  final double latitude;
  final double longitude;

  const PlacesMarker({
    required this.mediaId,
    required this.mediaTitle,
    required this.thumbnail,
    required this.latitude,
    required this.longitude,
  });

  static PlacesMarker? fromFeature(Map<String, dynamic> feature) {
    final props = feature['properties'] as Map<String, dynamic>?;
    final geometry = feature['geometry'] as Map<String, dynamic>?;
    if (props == null || geometry == null) return null;
    if (geometry['type'] != 'Point') return null;

    final coords = geometry['coordinates'] as List<dynamic>?;
    if (coords == null || coords.length < 2) return null;

    final thumb = props['thumbnail'] as Map<String, dynamic>?;
    if (thumb == null) return null;

    return PlacesMarker(
      mediaId: props['media_id'].toString(),
      mediaTitle: props['media_title'] as String? ?? '',
      thumbnail: Thumbnail.fromJson(thumb),
      // GeoJSON orders coordinates as [longitude, latitude].
      longitude: (coords[0] as num).toDouble(),
      latitude: (coords[1] as num).toDouble(),
    );
  }
}

/// One file of an album, as copying it onto the phone needs it.
class SyncMedia {
  final String id;
  final String title;
  final MediaType type;

  /// The original's address and size; null when the server offers none.
  final String? url;
  final int size;

  const SyncMedia({
    this.id = '',
    required this.title,
    required this.type,
    required this.url,
    required this.size,
  });

  factory SyncMedia.fromJson(Map<String, dynamic> json) {
    final downloads = (json['downloads'] as List<dynamic>? ?? const [])
        .map((e) => MediaDownload.fromJson(e as Map<String, dynamic>));
    final original = downloads
        .where((d) => d.title.toLowerCase() == 'original' && d.url.isNotEmpty)
        .firstOrNull;
    return SyncMedia(
      id: json['id']?.toString() ?? '',
      title: json['title'] as String? ?? '',
      type: _mediaTypeFrom(json['type'] as String?),
      url: original?.url,
      size: original?.fileSize ?? 0,
    );
  }
}

/// One page of [SyncMedia] of an album, and its sub-albums.
class SyncAlbumPage {
  final String title;
  final List<SyncMedia> media;
  final List<({String id, String title})> subAlbums;

  const SyncAlbumPage({
    required this.title,
    required this.media,
    required this.subAlbums,
  });

  factory SyncAlbumPage.fromJson(Map<String, dynamic> json) => SyncAlbumPage(
    title: json['title'] as String? ?? '',
    media: [
      for (final item in json['media'] as List<dynamic>? ?? const [])
        SyncMedia.fromJson(item as Map<String, dynamic>),
    ],
    subAlbums: [
      for (final album in json['subAlbums'] as List<dynamic>? ?? const [])
        (
          id: (album as Map<String, dynamic>)['id'].toString(),
          title: album['title'] as String? ?? '',
        ),
    ],
  );
}
