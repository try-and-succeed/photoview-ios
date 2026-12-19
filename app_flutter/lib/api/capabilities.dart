import 'client.dart';

/// A server feature the app can use only if this particular instance has it.
///
/// Photoview instances are self-hosted and updated whenever their owner gets
/// round to it, so the app talks to a spread of versions at once. Introspection
/// is disabled on the server, so the schema cannot simply be read — each
/// feature has to be asked about.
enum Capability {
  /// `UserPreferences.searchResultLimit`, so the search limit can be stored
  /// server-side instead of only on this device.
  searchLimitPreference,

  /// `UserPreferences.showAlbumTree`.
  albumTreePreference,

  /// `albumTreeChildren`, which fetches the children of many albums at once.
  albumTree,

  /// `scannerQueueStatus` and the scan mutations, whichever shape the queue
  /// comes in — see [scannerQueueCounts].
  scanner,

  /// `scannerQueueStatus` as an object: the running jobs and the first few
  /// queued ones under `jobs`, and how many run, wait and have finished as
  /// counts. Older servers answer a list of every job instead. The new shape
  /// replaced the old one outright, so a server has exactly one of them.
  scannerQueueCounts,

  /// The `countDirection` argument of `myFaceGroups`, which pages the people
  /// fewest photos first. Without it the unnamed can only come most first.
  faceGroupCountDirection,

  /// Faces a person has confirmed, the review flag, and re-identification
  /// against confirmed faces: `ImageFace.verified`/`needsReview`,
  /// `setMediaFacesVerified`, `setImageFacesVerified`, `myMediaNeedingReview`
  /// and `reclassifyFaceGroups`. They arrived on the server together, so one
  /// capability stands for all of them.
  faceVerification,

  /// The `onlyNewSubAlbums` argument of `scanAlbum`: the album's own media,
  /// plus those of its direct sub-directories that are not albums yet, each
  /// with everything below it. Existing sub-albums are left alone.
  scanAlbumNewSubAlbums,

  /// `mergeSimilarUnlabeledFaceGroups`: proposals to join unnamed groups
  /// without a confirmed face whose faces look alike, as a dry run or for
  /// real.
  mergeUnlabeledFaceGroups,

  /// `setImageFacesNeedsReview`: sets or clears a face's review flag and
  /// nothing else — not its confirmation, not its group.
  faceNeedsReview,

  /// `refreshAlbumMetadata`: reads the date taken and the EXIF data of an
  /// album's own media from their files again. A scan reads them only from
  /// files it has not seen before.
  refreshAlbumMetadata,
}

/// What is known about one capability.
///
/// [unknown] is not a loading state: it is a lasting answer meaning the
/// question could not be settled, usually because the probe was refused. The
/// UI renders it as absent rather than as a spinner, so a feature never
/// flickers into view and out again.
enum CapabilityState { unknown, supported, unsupported }

/// The server does not have a field this app asked for.
///
/// A subclass of [ApiException] on purpose: every existing `catch` on
/// ApiException keeps working, and a raw `Cannot query field …` can no longer
/// reach the user as an error message.
class UnsupportedFieldException extends ApiException {
  /// The field the server rejected, e.g. `albumTreeChildren`.
  final String field;

  /// The GraphQL type it was asked for on, e.g. `Query`. Null when the server
  /// complained about an argument rather than a field.
  final String? type;

  UnsupportedFieldException({required this.field, this.type})
    : super(
        'Your Photoview server does not support this yet '
        '(it has no "$field"${type == null ? '' : ' on $type'}).',
      );

  /// Capabilities this rejection rules out.
  Set<Capability> get ruledOut => capabilitiesNamedBy(field);
}

/// Fields whose absence identifies each capability.
///
/// More than one per capability, because a feature can be missing at two
/// depths: an old server may not have `myUserPreferences` at all, in which
/// case neither preference exists either.
const _identifyingFields = <Capability, Set<String>>{
  Capability.searchLimitPreference: {'searchResultLimit', 'myUserPreferences'},
  Capability.albumTreePreference: {'showAlbumTree', 'myUserPreferences'},
  Capability.albumTree: {'albumTreeChildren'},
  Capability.scanner: {
    'scannerQueueStatus',
    'scanAlbum',
    'cancelScanJob',
    'cancelAllScanJobs',
  },
  // On a list-shaped server the count is refused on the job type, and on one
  // without the scanner the whole field is. The real request names `jobs`
  // first, so that is the field a list-shaped server refuses it on.
  Capability.scannerQueueCounts: {
    'scannerQueueStatus',
    'runningCount',
    'jobs',
  },
  Capability.faceGroupCountDirection: {'countDirection'},
  Capability.faceVerification: {
    'verifiedFaceCount',
    'reviewFaceCount',
    'verified',
    'needsReview',
    'assignedBy',
    'setMediaFacesVerified',
    'setImageFacesVerified',
    'myMediaNeedingReview',
    'reclassifyFaceGroups',
    // The argument on `imageFaces` that the people list's status asks with —
    // no other request of the app names an argument of that name.
    'filter',
  },
  // With the scanner's own fields: the choice sits on the scan button, which a
  // server without the scanner does not get, and the batched probe — a query,
  // which cannot ask about a mutation — still settles this for such a server
  // in its one round trip.
  Capability.scanAlbumNewSubAlbums: {
    'scannerQueueStatus',
    'scanAlbum',
    'onlyNewSubAlbums',
  },
  // With the confirming's field: the merge leaves out every group with a
  // confirmed face, so it came after confirming, and a server without that
  // is settled by the batched probe — a query — in its one round trip.
  Capability.mergeUnlabeledFaceGroups: {
    'verifiedFaceCount',
    'mergeSimilarUnlabeledFaceGroups',
  },
  // Likewise: the flag it sets came with confirming.
  Capability.faceNeedsReview: {'verifiedFaceCount', 'setImageFacesNeedsReview'},
  // Related to no query field, so only its own probe settles it.
  Capability.refreshAlbumMetadata: {'refreshAlbumMetadata'},
};

/// An argument no server has, named in a probe that must never run.
///
/// GraphQL validates the whole document before executing any of it and
/// reports every unknown argument at once — checked against a live instance.
/// A probe naming this one is therefore refused at validation whatever else
/// it asks, so it can ask about a mutation's argument without performing the
/// mutation; and the refusal naming this argument is the proof that the
/// server did validate the field it sits on.
const probeSentinel = 'photoviewProbeSentinel';

/// Capabilities probed with a mutation, made safe by [probeSentinel], and the
/// mutation each is probed on. Their evidence is a refusal of the sentinel on
/// that mutation that names nothing of theirs, since such a probe never
/// returns data.
///
/// The mutation counts: the refusal names the field it was refused on
/// (`… on field "Mutation.scanAlbum"`), and only that capability's probe was
/// validated by it. Taken as evidence for every capability of this kind, the
/// probe of one would have reported the others as present.
const _probedByMutation = {
  Capability.scanAlbumNewSubAlbums: 'scanAlbum',
  Capability.mergeUnlabeledFaceGroups: 'mergeSimilarUnlabeledFaceGroups',
  Capability.faceNeedsReview: 'setImageFacesNeedsReview',
  Capability.refreshAlbumMetadata: 'refreshAlbumMetadata',
};

/// Whether [capability] is probed with a mutation rather than a query.
bool probedByMutation(Capability capability) =>
    _probedByMutation.containsKey(capability);

/// Capabilities that a rejection of [field] rules out.
Set<Capability> capabilitiesNamedBy(String field) => {
  for (final entry in _identifyingFields.entries)
    if (entry.value.contains(field)) entry.key,
};

/// The key under which a capability's positive evidence appears in the probe's
/// data, as `topLevelField` and, where it is nested, `withinField`.
const _evidence = <Capability, ({String topLevelField, String? withinField})>{
  Capability.searchLimitPreference: (
    topLevelField: 'myUserPreferences',
    withinField: 'searchResultLimit',
  ),
  Capability.albumTreePreference: (
    topLevelField: 'myUserPreferences',
    withinField: 'showAlbumTree',
  ),
  Capability.albumTree: (topLevelField: 'albumTreeChildren', withinField: null),
  Capability.scanner: (topLevelField: 'scannerQueueStatus', withinField: null),
  // Under an alias of its own, like faceVerification below.
  Capability.scannerQueueCounts: (
    topLevelField: 'scannerQueueCounts',
    withinField: null,
  ),
  Capability.faceGroupCountDirection: (
    topLevelField: 'myFaceGroups',
    withinField: null,
  ),
  // Under an alias of its own: `myFaceGroups` already answers for the count
  // direction, and the key is what counts as evidence.
  Capability.faceVerification: (
    topLevelField: 'faceVerification',
    withinField: null,
  ),
};

/// Asks about every capability in one round trip.
///
/// GraphQL validation reports all offending fields at once, so a single
/// document is enough to learn about several missing features — verified
/// against a live instance, which answered five separate "Cannot query field"
/// errors for one request.
///
/// Takes no variables on purpose. The empty album list is an inline literal so
/// that every probe, batched or single, is a bare document: passing a variable
/// that a document does not declare works on this server but is not something
/// to rely on from an app whose whole job here is to cope with servers that
/// differ.
const capabilityProbeDocument = '''
query photoviewCapabilities {
  myUserPreferences {
    searchResultLimit
    showAlbumTree
  }
  albumTreeChildren(albumIds: []) {
    albumId
  }
  scannerQueueStatus {
    __typename
  }
  scannerQueueCounts: scannerQueueStatus {
    runningCount
  }
  myFaceGroups(countDirection: ASC, paginate: {limit: 0}) {
    id
  }
  faceVerification: myFaceGroups(paginate: {limit: 0}) {
    verifiedFaceCount
  }
}
''';

/// Probes for one capability on its own, for whatever the batch left unclear.
String singleCapabilityProbeDocument(
  Capability capability,
) => switch (capability) {
  Capability.searchLimitPreference =>
    'query photoviewCapability { myUserPreferences { searchResultLimit } }',
  Capability.albumTreePreference =>
    'query photoviewCapability { myUserPreferences { showAlbumTree } }',
  Capability.albumTree =>
    'query photoviewCapability '
        '{ albumTreeChildren(albumIds: []) { albumId } }',
  // Only the type name, which both shapes of the queue answer: asking for a
  // job's `status` made a server with the newer shape look like one without
  // the scanner, and every scan button disappeared.
  Capability.scanner =>
    'query photoviewCapability { scannerQueueStatus { __typename } }',
  Capability.scannerQueueCounts =>
    'query photoviewCapability '
        '{ scannerQueueCounts: scannerQueueStatus { runningCount } }',
  // A limit of 0 so the answer is an empty list: the argument is what is
  // being asked about, not the people.
  Capability.faceGroupCountDirection =>
    'query photoviewCapability '
        '{ myFaceGroups(countDirection: ASC, paginate: {limit: 0}) { id } }',
  Capability.faceVerification =>
    'query photoviewCapability { faceVerification: '
        'myFaceGroups(paginate: {limit: 0}) { verifiedFaceCount } }',
  // Never runs: the sentinel fails validation, see [probeSentinel]. Album 0
  // does not exist either, so even a server that skipped validation would
  // only answer "not found".
  Capability.scanAlbumNewSubAlbums =>
    'mutation photoviewCapability { scanAlbum(albumId: "0", '
        'onlyNewSubAlbums: true, $probeSentinel: true) { success } }',
  // Never runs either, and a dry run besides: even a server that skipped
  // validation would only propose, not merge.
  Capability.mergeUnlabeledFaceGroups =>
    'mutation photoviewCapability { mergeSimilarUnlabeledFaceGroups('
        'dryRun: true, $probeSentinel: true) { sourceFaceGroupIDs } }',
  // Never runs either, and with no faces besides.
  Capability.faceNeedsReview =>
    'mutation photoviewCapability { setImageFacesNeedsReview('
        'imageFaceIDs: [], needsReview: false, $probeSentinel: true) { id } }',
  // Never runs either. Album 0 does not exist, so a server that skipped
  // validation would only answer "unauthorized" — the answer it gives for an
  // album that is missing as for one that is someone else's.
  Capability.refreshAlbumMetadata =>
    'mutation photoviewCapability { refreshAlbumMetadata(albumId: "0", '
        '$probeSentinel: true) { refreshed } }',
};

/// What the server said about every capability.
class ServerCapabilities {
  final Map<Capability, CapabilityState> states;

  const ServerCapabilities(this.states);

  static const unknownToAll = ServerCapabilities({});

  CapabilityState operator [](Capability capability) =>
      states[capability] ?? CapabilityState.unknown;

  bool has(Capability capability) =>
      this[capability] == CapabilityState.supported;

  /// Capabilities still to be asked about individually.
  Iterable<Capability> get unresolved =>
      Capability.values.where((c) => this[c] == CapabilityState.unknown);

  ServerCapabilities merge(Map<Capability, CapabilityState> newer) =>
      ServerCapabilities({...states, ...newer});

  /// Forgets that [capability] was supported, after a real call proved it is
  /// not. Lets a wrong "supported" heal itself without waiting for an expiry.
  ServerCapabilities downgrade(Capability capability) =>
      merge({capability: CapabilityState.unsupported});

  @override
  String toString() => 'ServerCapabilities($states)';
}

/// Reads one probe response.
///
/// The safety rule, and the reason this is a function rather than a few lines
/// inline: a capability is only ever marked [CapabilityState.unsupported] when
/// an error names its field, and only marked [CapabilityState.supported] when
/// the data actually carries it. Never the absence of an error — an error
/// limit, a cascade, or an authorization failure that suppresses part of a
/// response would otherwise poison every capability in the batch at once.
Map<Capability, CapabilityState> readProbe({
  Map<String, dynamic>? data,
  List<String> errorMessages = const [],
}) {
  final result = <Capability, CapabilityState>{};
  // The mutations the sentinel was refused on.
  final sentinelRefusedOn = <String>{};

  for (final message in errorMessages) {
    final field = unsupportedFieldIn(message);
    if (field == null) continue;
    if (field == probeSentinel) {
      final on = _unknownArgument.firstMatch(message)?.group(2);
      // "Mutation.scanAlbum" — the field after the type.
      if (on != null) sentinelRefusedOn.add(on.split('.').last);
      continue;
    }

    for (final capability in capabilitiesNamedBy(field)) {
      result[capability] = CapabilityState.unsupported;
    }
  }

  // The sentinel refused on a mutation means that mutation was validated,
  // and every argument the server lacks would have been refused alongside it.
  for (final entry in _probedByMutation.entries) {
    if (sentinelRefusedOn.contains(entry.value)) {
      result.putIfAbsent(entry.key, () => CapabilityState.supported);
    }
  }

  if (data != null) {
    for (final entry in _evidence.entries) {
      if (result[entry.key] == CapabilityState.unsupported) continue;

      final top = entry.value.topLevelField;
      if (!data.containsKey(top)) continue;

      final nested = entry.value.withinField;
      if (nested == null) {
        result[entry.key] = CapabilityState.supported;
        continue;
      }

      // A null value is a legitimate answer — the live server returns
      // `searchResultLimit: null` when the preference is simply unset — so it
      // is the key that counts as evidence, not the value.
      final container = data[top];
      if (container is Map<String, dynamic> && container.containsKey(nested)) {
        result[entry.key] = CapabilityState.supported;
      }
    }
  }

  return result;
}

/// Matches a server that rejected a field, as opposed to any other error.
///
/// Both wordings taken from a live instance:
///   Cannot query field "albumId" on type "ScannerQueueItem".
///   Unknown argument "showHidden" on field "Query.myAlbums".
final _cannotQueryField = RegExp(
  r'Cannot query field "([^"]+)" on type "([^"]+)"',
);
final _unknownArgument = RegExp(
  r'Unknown argument "([^"]+)" on field "([^"]+)"',
);

/// The field named by [message], or null if it is not a rejection at all.
String? unsupportedFieldIn(String message) =>
    (_cannotQueryField.firstMatch(message) ??
            _unknownArgument.firstMatch(message))
        ?.group(1);

/// The field and type named by [message], for building an exception.
({String field, String? type})? unsupportedFieldAndTypeIn(String message) {
  final field = _cannotQueryField.firstMatch(message);
  if (field != null) {
    return (field: field.group(1)!, type: field.group(2));
  }

  final argument = _unknownArgument.firstMatch(message);
  if (argument != null) {
    // For an argument the second group names the field it sits on, which is
    // not a type — so it is not reported as one.
    return (field: argument.group(1)!, type: null);
  }

  return null;
}
