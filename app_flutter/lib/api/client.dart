import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:graphql/client.dart';

import '../util/word_filter.dart';

import 'capabilities.dart';
import 'media_order.dart';
import 'models.dart';
import 'queries.dart';
import 'session.dart';
import 'trusted_certificates.dart';

/// Raised when the server rejects our credentials and the user must sign in again.
class UnauthorizedException implements Exception {
  const UnauthorizedException();

  @override
  String toString() => 'Your sign-in is no longer accepted.';
}

/// A failure the app itself can name, so it can be said in the user's
/// language. The English message stays for logs and tests.
enum ApiProblem {
  invalidInstanceUrl,
  noTlsHandshake,
  loginFailed,
  noData,
  noAnswer,
  httpStatus,
  certificateNotTrusted,
  unreachable,
  notGraphql,
  timeout,
  unknown,
  albumNotFound,
  mediaNotFound,
  personNotFound,
  invalidMapJson,
  invalidMapShape,
  scanRefused,
  albumChanging,
  archiveBroken,
}

class ApiException implements Exception {
  final String message;

  /// Null when [message] is the server's own words, which are shown as sent.
  final ApiProblem? problem;

  /// What the problem is about: an address, a status code, an OS error.
  final String? detail;

  const ApiException(this.message, {this.problem, this.detail});

  @override
  String toString() => message;
}

/// The server refused this particular request for this user.
///
/// The sign-in is still good — an album someone else owns, a scan they may not
/// start. A subclass of [ApiException] so existing handling keeps working, and
/// deliberately *not* [UnauthorizedException]: signing out over it would throw
/// away a working session for something that will be refused just as firmly
/// after signing in again.
class PermissionDeniedException extends ApiException {
  const PermissionDeniedException()
    : super('Your account is not allowed to do that.');
}

class LoginFailure implements Exception {
  final String message;

  /// As on [ApiException]: null when [message] is the server's own words.
  final ApiProblem? problem;
  final String? detail;

  const LoginFailure(this.message, {this.problem, this.detail});

  LoginFailure.from(ApiException failure)
    : this(failure.message, problem: failure.problem, detail: failure.detail);

  @override
  String toString() => message;
}

/// The host presented a certificate the device does not trust — typical of a
/// self-hosted instance behind a private certificate authority. Carries the
/// endpoint so the UI can show the user which certificate to inspect.
class CertificateNotTrustedException implements Exception {
  final Uri endpoint;
  const CertificateNotTrustedException(this.endpoint);

  @override
  String toString() =>
      "The certificate presented by ${endpoint.host} is not trusted.";
}

/// The graphql package defaults to a 5 second request timeout, which a
/// self-hosted instance blows past on the heavier queries — face groups, a
/// 200-item timeline page, or a cluster holding hundreds of media.
const _requestTimeout = Duration(seconds: 60);

/// Re-identifying a person with thousands of faces compares each of them and,
/// for real, writes them one by one in a single transaction. That outlasts
/// [_requestTimeout] on a small server, and a mutation that times out is never
/// retried — the user would be told it failed while the server finishes it.
const reclassifyTimeout = Duration(minutes: 5);

/// Reading an album's metadata again runs exiftool once per file, and the
/// server answers only when it has been through all of them: minutes for an
/// album of a few hundred photos on a Raspberry Pi. Not retried on a timeout
/// either — a second run costs the same time again.
const refreshAlbumMetadataTimeout = Duration(minutes: 15);

/// Starting a scan is answered only once the server has gone through the
/// album's folders and queued what it found, which for a whole library takes
/// minutes. Giving up before that reports a failure while the scan starts.
const scanAlbumTimeout = Duration(minutes: 5);

/// What reading an album's metadata again came to.
typedef MetadataRefresh = ({int refreshed, int failed});

class PhotoviewClient {
  final Session session;
  final GraphQLClient _client;

  PhotoviewClient(this.session)
    : _client = GraphQLClient(
        link: HttpLink(
          session.endpoint.toString(),
          defaultHeaders: session.headers,
        ),
        cache: GraphQLCache(),
        queryRequestTimeout: _requestTimeout,
        defaultPolicies: DefaultPolicies(
          query: Policies(fetch: FetchPolicy.networkOnly),
          mutate: Policies(fetch: FetchPolicy.networkOnly),
        ),
      );

  // ---------------------------------------------------------------- login

  /// Signs in against [instance], trying `/graphql` and falling back to
  /// `/api/graphql` the way the server is commonly deployed behind a prefix.
  static Future<Session> login({
    required String instance,
    required String username,
    required String password,
  }) async {
    final bases = candidateBases(instance);
    if (bases.isEmpty) {
      throw const LoginFailure(
        'Invalid instance URL',
        problem: ApiProblem.invalidInstanceUrl,
      );
    }

    final candidates = [
      for (final base in bases) ...[
        base.resolve('graphql'),
        if (!base.pathSegments.contains('api')) base.resolve('api/graphql'),
      ],
    ];

    return attemptCandidates(
      candidates,
      (endpoint) => _authorize(
        endpoint: endpoint,
        username: username,
        password: password,
      ),
      presentsCertificate: (endpoint) async =>
          await probeCertificate(endpoint) != null,
    );
  }

  /// Tries each candidate endpoint in turn until one signs in.
  ///
  /// Separate from [login] so the stopping rules can be tested without a
  /// server: which failures are worth trying the next candidate for is a
  /// security property, not a detail.
  ///
  /// [presentsCertificate] tells a TLS failure *about a certificate* apart
  /// from a TLS failure because there was none — Dart reports both as a
  /// TlsException, but only the first is a question for the user.
  @visibleForTesting
  static Future<Session> attemptCandidates(
    List<Uri> candidates,
    Future<Session> Function(Uri endpoint) authorize, {
    required Future<bool> Function(Uri endpoint) presentsCertificate,
  }) async {
    Object? lastError;

    for (final endpoint in candidates) {
      try {
        return await authorize(endpoint);
      } on LoginFailure {
        // The server answered and refused the credentials — no point retrying
        // the other path prefix.
        rethrow;
      } on CertificateNotTrustedException catch (error) {
        if (await presentsCertificate(endpoint)) {
          // A certificate the device rejected: the user is asked about it,
          // which the other path prefix on the same host cannot change.
          rethrow;
        }

        // No certificate at all — most likely a port serving plain HTTP. Not
        // a trust question, so it is reported as what it is, with the way to
        // connect if plain HTTP is really what the user wants.
        lastError = ApiException(
          '${error.endpoint.host} did not complete a TLS handshake. If it '
          'only serves plain HTTP, type http://${error.endpoint.authority} '
          'to connect without encryption.',
          problem: ApiProblem.noTlsHandshake,
          detail: error.endpoint.authority,
        );
      } catch (error) {
        lastError = error;
      }
    }

    throw LoginFailure.from(_describe(lastError));
  }

  static Future<Session> _authorize({
    required Uri endpoint,
    required String username,
    required String password,
  }) async {
    final client = GraphQLClient(
      link: HttpLink(endpoint.toString()),
      cache: GraphQLCache(),
      queryRequestTimeout: _requestTimeout,
    );

    final result = await client.mutate(
      MutationOptions(
        document: gql(authorizeUserMutation),
        variables: {'username': username, 'password': password},
        fetchPolicy: FetchPolicy.networkOnly,
      ),
    );

    if (result.hasException) {
      if (_causeOf(result.exception!) is TlsException) {
        throw CertificateNotTrustedException(endpoint);
      }
      throw _describe(result.exception);
    }

    final auth = result.data?['authorizeUser'] as Map<String, dynamic>?;
    if (auth == null) {
      throw const ApiException(
        'No data returned from server',
        problem: ApiProblem.noData,
      );
    }

    final token = auth['token'] as String?;
    if (auth['success'] != true || token == null) {
      final said = auth['status'] as String?;
      throw said == null
          ? const LoginFailure('Login failed', problem: ApiProblem.loginFailed)
          : LoginFailure(said);
    }

    return Session(endpoint: endpoint, token: token);
  }

  /// Bases to try for what the user typed.
  ///
  /// A bare host like `192.168.0.47:8080` is tried over HTTPS only. Plain HTTP
  /// is used when the user types `http://` and never as a fallback: whoever
  /// can make the HTTPS attempt fail on a LAN — refuse it, stall it, or answer
  /// without TLS — could otherwise answer the HTTP attempt too and receive the
  /// password in the clear, without the user ever having chosen HTTP.
  /// An explicit scheme is taken at face value.
  @visibleForTesting
  static List<Uri> candidateBases(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return const [];

    final uri = _normalizeBase(text.contains('://') ? text : 'https://$text');
    return uri == null ? const [] : [uri];
  }

  /// Guarantees a trailing slash so [Uri.resolve] appends rather than replaces
  /// the final path segment.
  static Uri? _normalizeBase(String raw) {
    final text = raw.endsWith('/') ? raw : '$raw/';

    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;

    return uri;
  }

  /// Digs the transport-level cause out of gql's wrapping.
  static Object? _causeOf(Object error) {
    if (error is OperationException) {
      final link = error.linkException;
      return link == null ? error : (link.originalException ?? link);
    }
    if (error is LinkException) return error.originalException ?? error;
    return error;
  }

  static ApiException _describe(Object? error) {
    if (error is ApiException) return error;
    if (error is OperationException) {
      // What the server said beats how the transport failed: a non-200 with a
      // GraphQL body would otherwise be reported as an HTTP status.
      final errors = graphqlErrorsOf(error);
      if (errors.isNotEmpty) {
        return fromServerMessage(errors.map((e) => e.message).join(', '));
      }

      final link = error.linkException;
      if (link != null) return _describeLink(link);
    }
    if (error is LinkException) return _describeLink(error);
    return _describeCause(error);
  }

  /// The server's own words, named where the app knows what they mean.
  ///
  /// A person that is gone — merged into someone else on another device while
  /// this one still lists them — is refused, since server 7a4ece2, with
  /// "face group does not exist or is not owned by the user", for opening the
  /// person and for moving, merging into or naming them. Before, the server
  /// answered with an empty person of id 0.
  @visibleForTesting
  static ApiException fromServerMessage(String message) =>
      message.contains('face group does not exist')
      ? ApiException(message, problem: ApiProblem.personNotFound)
      : ApiException(message);

  static ApiException _describeLink(LinkException link) {
    if (link is ServerException) {
      final errors = link.parsedResponse?.errors;
      if (errors != null && errors.isNotEmpty) {
        return fromServerMessage(errors.map((e) => e.message).join(', '));
      }

      // No body at all — the connection may never have produced one. Falling
      // through to toString() here would show the user gql's internal
      // representation, so say what little is known instead.
      final cause = link.originalException;
      final status = link.statusCode;
      if (cause == null) {
        return status == null
            ? const ApiException(
                'The server did not answer the request.',
                problem: ApiProblem.noAnswer,
              )
            : ApiException(
                'The server returned HTTP $status.',
                problem: ApiProblem.httpStatus,
                detail: '$status',
              );
      }
    }
    return _describeCause(link.originalException ?? link);
  }

  /// Names the underlying cause. Collapsing everything into one "could not
  /// reach the server" hides the two failures self-hosted instances actually
  /// hit: an untrusted certificate, and a URL that is not the GraphQL endpoint.
  static ApiException _describeCause(Object? error) {
    if (error is TlsException) {
      final reason = error.osError?.message ?? error.message;
      return ApiException(
        "The server's certificate is not trusted ($reason). Self-hosted "
        'instances often use a private certificate authority.',
        problem: ApiProblem.certificateNotTrusted,
        detail: reason,
      );
    }
    if (error is SocketException) {
      return ApiException(
        'Could not reach the server: ${error.message}',
        problem: ApiProblem.unreachable,
        detail: error.message,
      );
    }
    if (error is FormatException) {
      return const ApiException(
        'The server did not return GraphQL. Check the instance URL.',
        problem: ApiProblem.notGraphql,
      );
    }
    if (error is TimeoutException) {
      return const ApiException(
        'The server took too long to answer.',
        problem: ApiProblem.timeout,
      );
    }
    return ApiException(
      error?.toString() ?? 'Unknown error',
      problem: ApiProblem.unknown,
      detail: error?.toString(),
    );
  }

  // ------------------------------------------------------------- querying

  Future<Map<String, dynamic>> _query(
    String document, [
    Map<String, dynamic> variables = const {},
  ]) async {
    final result = await _client.query(
      QueryOptions(document: gql(document), variables: variables),
    );
    return _unwrap(result);
  }

  /// Runs a mutation, exactly once.
  ///
  /// Queries are safe to repeat, mutations are not, and the difference is not
  /// visible at the call site once a failure has been turned into an
  /// exception — so the rule lives here: **a failed mutation is never retried
  /// automatically**, a timeout included. A timeout says nothing about whether
  /// the server carried the change out; retrying would risk doing it twice,
  /// and the second request runs to completion even when the server
  /// deduplicates the work. Retrying is the user's decision.
  Future<Map<String, dynamic>> _mutate(
    String document, [
    Map<String, dynamic> variables = const {},
    Duration? timeout,
  ]) async {
    final result = await _client.mutate(
      MutationOptions(
        document: gql(document),
        variables: variables,
        queryRequestTimeout: timeout,
      ),
    );
    return _unwrap(result);
  }

  Map<String, dynamic> _unwrap(QueryResult result) {
    if (result.hasException) {
      final exception = result.exception!;

      // Order matters. A rejected sign-in is decided first, because it is the
      // only outcome that ends the session; a missing field is decided next,
      // so a schema mismatch is reported as such instead of reaching the user
      // as a raw `Cannot query field …`; a refusal of this one request is
      // reported as such; anything else is generic.
      if (isUnauthorized(exception)) throw const UnauthorizedException();

      final unsupported = unsupportedFieldException(exception);
      if (unsupported != null) throw unsupported;

      if (isPermissionDenied(exception)) {
        throw const PermissionDeniedException();
      }

      // A pinned certificate can stop matching mid-session — Caddy's internal
      // CA renews twice a day — and every request then fails. Raised as the
      // typed exception rather than a sentence so the screen showing it can
      // offer to look at the new certificate instead of only "Retry", which
      // would fail exactly the same way for ever.
      if (_causeOf(exception) is TlsException) {
        throw CertificateNotTrustedException(session.endpoint);
      }

      throw _describe(exception);
    }

    final data = result.data;
    if (data == null) {
      throw const ApiException(
        'No data returned from server',
        problem: ApiProblem.noData,
      );
    }

    return data;
  }

  /// Whether [exception] means the sign-in is no longer accepted, as opposed to
  /// any other failure.
  ///
  /// This is the decision that signs the user out, so it rests on the one
  /// signal that actually means it. Measured against a live instance:
  ///
  ///   * an invalid or expired token is rejected by the HTTP middleware with
  ///     **401** and the plain body `invalid authorization token`;
  ///   * being refused a particular album, scan or field comes back as HTTP
  ///     **200** with the GraphQL error `unauthorized`.
  ///
  /// So the message is not evidence of anything. Treating it as such signed a
  /// perfectly valid user out the moment they touched an album they do not
  /// own — which is exactly what the scanner and the album tree let them do.
  ///
  /// A timeout, a socket error, a 5xx and a permission refusal all fall
  /// through and leave the session alone.
  @visibleForTesting
  static bool isUnauthorized(OperationException exception) =>
      httpStatusOf(exception) == 401;

  /// The HTTP status behind [exception], whichever shape it arrived in.
  ///
  /// Necessary because this server's 401 body is the plain text `invalid
  /// authorization token`, not GraphQL. The library cannot parse that, so it
  /// raises `HttpLinkParserException` — a sibling of [ServerException] with no
  /// `statusCode` of its own, only the raw response. Reading only
  /// `ServerException.statusCode` meant the single signal that ends a session
  /// never fired at all: an expired sign-in would have left the user stuck
  /// with a parser error and no prompt to sign in again.
  @visibleForTesting
  static int? httpStatusOf(OperationException exception) {
    final link = exception.linkException;

    if (link is HttpLinkParserException) return link.response.statusCode;
    if (link is HttpLinkServerException) return link.response.statusCode;
    if (link is ServerException) return link.statusCode;

    return null;
  }

  /// Whether the server refused this particular request to this user.
  ///
  /// Distinct from [isUnauthorized]: the sign-in is fine, this one thing is
  /// not allowed. Signing out over it would be both wrong and useless.
  @visibleForTesting
  static bool isPermissionDenied(OperationException exception) =>
      graphqlErrorsOf(exception).any(_isAuthError);

  /// Every GraphQL error in [exception], from both places they can hide.
  ///
  /// `graphqlErrors` is only populated for a 200 response. When the server
  /// answers with a non-200 status it still returns a GraphQL body, and those
  /// errors arrive inside the [ServerException]'s parsed response instead.
  /// Reading only the first list reports the HTTP status as though it were a
  /// transport failure and loses what the server actually said.
  @visibleForTesting
  static List<GraphQLError> graphqlErrorsOf(OperationException exception) {
    final link = exception.linkException;
    final parsed = link is ServerException ? link.parsedResponse?.errors : null;

    return [...exception.graphqlErrors, ...?parsed];
  }

  /// The first "this field does not exist" error in [exception], if any.
  @visibleForTesting
  static UnsupportedFieldException? unsupportedFieldException(
    OperationException exception,
  ) {
    for (final error in graphqlErrorsOf(exception)) {
      final named = unsupportedFieldAndTypeIn(error.message);
      if (named != null) {
        return UnsupportedFieldException(field: named.field, type: named.type);
      }
    }

    return null;
  }

  /// Asks the server which of the newer features it has.
  ///
  /// Deliberately does not go through [_unwrap]: a probe must never be able to
  /// sign the user out. Field-level authorization errors arrive inside an
  /// otherwise successful response, so running probes through the normal path
  /// would let a query about, say, the scanner queue end a perfectly good
  /// session for a non-admin. An unanswerable probe leaves the capability
  /// [CapabilityState.unknown] and the next real request settles the session
  /// question on its own.
  Future<Map<Capability, CapabilityState>> probeCapabilities() async {
    final batch = await _probe(capabilityProbeDocument);
    var found = readProbe(data: batch.data, errorMessages: batch.messages);

    // A server that never answered will not answer the follow-ups either, and
    // each of those waits out the full request timeout: four more in sequence
    // turn one unreachable server into minutes of every capability-gated
    // control staying hidden. Everything simply stays unknown.
    if (!batch.answered) return found;

    // Whatever the batch could not settle is asked again on its own, so one
    // suppressed or truncated error cannot leave a whole group unknown.
    for (final capability in ServerCapabilities(found).unresolved) {
      final single = await _probe(
        singleCapabilityProbeDocument(capability),
        mutation: probedByMutation(capability),
      );
      if (!single.answered) break;

      found = {
        ...found,
        ...readProbe(data: single.data, errorMessages: single.messages),
      };
    }

    return found;
  }

  /// Runs one probe.
  ///
  /// [answered] distinguishes "the server said something" — data, GraphQL
  /// errors, or both — from "nothing came back", which is what a timeout or an
  /// unreachable host looks like.
  ///
  /// [mutation] for a probe written as one — see [probeSentinel], which keeps
  /// it from ever running.
  Future<({Map<String, dynamic>? data, List<String> messages, bool answered})>
  _probe(String document, {bool mutation = false}) async {
    final result = mutation
        ? await _client.mutate(
            MutationOptions(
              document: gql(document),
              fetchPolicy: FetchPolicy.networkOnly,
            ),
          )
        : await _client.query(
            QueryOptions(
              document: gql(document),
              fetchPolicy: FetchPolicy.networkOnly,
            ),
          );

    final exception = result.exception;
    final messages = exception == null
        ? const <String>[]
        : graphqlErrorsOf(exception).map((e) => e.message).toList();

    return (
      data: result.data,
      messages: messages,
      answered: result.data != null || messages.isNotEmpty,
    );
  }

  static bool _isAuthError(GraphQLError error) {
    final message = error.message.toLowerCase();
    return message.contains('unauthorized') ||
        message.contains('not authorized') ||
        message.contains('invalid token');
  }

  // -------------------------------------------------------------- methods

  /// The timeline, newest first.
  ///
  /// [fromDate] starts it further back: the server returns only media older
  /// than that. It is sent in UTC with a `Z`, because the server parses
  /// RFC 3339 and Dart writes a local `DateTime` without any offset at all —
  /// which would either fail to parse or be read as a time it is not. The
  /// stored dates are camera clock readings labelled UTC, so a bound meant as
  /// a clock reading has to come labelled the same way (`wallClockForServer`).
  Future<List<TimelineMedia>> timeline({
    required int limit,
    required int offset,
    DateTime? fromDate,
  }) async {
    final data = await _query(timelineQuery, {
      'limit': limit,
      'offset': offset,
      'fromDate': fromDate?.toUtc().toIso8601String(),
    });
    return (data['myTimeline'] as List<dynamic>? ?? const [])
        .map((e) => TimelineMedia.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<AlbumItem>> myAlbums() async {
    final data = await _query(myAlbumsQuery);
    return (data['myAlbums'] as List<dynamic>? ?? const [])
        .map((e) => AlbumItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// The album [albumId] sits in, for an album at the top of the user's
  /// albums: the root album the album list leaves out, if the user owns it;
  /// otherwise null.
  ///
  /// Taken from the album's `path` — see [albumParentQuery]. Such an album's
  /// owned ancestors are that root alone, so a path of exactly one album is
  /// the answer. An empty one means the parent is someone else's, or there
  /// is none; a longer one means the album is not at the top, and rather
  /// than lean on the order the server lists ancestors in, nothing is
  /// offered.
  Future<AlbumRef?> ownedParentAlbum(String albumId) async {
    final data = await _query(albumParentQuery, {'albumID': albumId});
    final album = data['album'] as Map<String, dynamic>?;
    final path = (album?['path'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    if (path.length != 1) return null;

    final parentId = path.single['id']?.toString();
    if (parentId == null) return null;

    return AlbumRef(
      id: parentId,
      title: path.single['title'] as String? ?? '',
    );
  }

  /// One page of an album's media in [order], with its sub-albums.
  ///
  /// Every page of one album has to be asked for in the same order, or the
  /// pages do not fit together.
  Future<AlbumPage> album({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    final data = await _query(singleAlbumQuery, {
      'albumID': albumId,
      'limit': limit,
      'offset': offset,
      'order': order.argument,
    });

    final album = data['album'] as Map<String, dynamic>?;
    if (album == null) {
      throw const ApiException(
        'Album not found',
        problem: ApiProblem.albumNotFound,
      );
    }

    return AlbumPage(
      title: album['title'] as String? ?? '',
      media: (album['media'] as List<dynamic>? ?? const [])
          .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      subAlbums: (album['subAlbums'] as List<dynamic>? ?? const [])
          .map((e) => AlbumItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// One page of an album's files for copying them onto the phone: each with
  /// the address and size of its original, and the album's sub-albums.
  Future<SyncAlbumPage> syncAlbumPage({
    required String albumId,
    required int limit,
    required int offset,
  }) async {
    final data = await _query(syncAlbumQuery, {
      'albumID': albumId,
      'limit': limit,
      'offset': offset,
    });
    final album = data['album'] as Map<String, dynamic>?;
    if (album == null) {
      throw const ApiException(
        'Album not found',
        problem: ApiProblem.albumNotFound,
      );
    }
    return SyncAlbumPage.fromJson(album);
  }

  /// The people, named before unnamed, then most photos first — or fewest
  /// first with [fewestFirst], which only a server with
  /// [Capability.faceGroupCountDirection] understands. [withStatus] also asks
  /// whether every face of each person is confirmed, which only a server with
  /// [Capability.faceVerification] understands.
  Future<List<FaceGroup>> faceGroups({
    required int limit,
    required int offset,
    bool fewestFirst = false,
    bool withStatus = false,
  }) async {
    final document = switch ((fewestFirst, withStatus)) {
      (false, false) => myFacesThumbnailsQuery,
      (true, false) => myFacesThumbnailsFewestFirstQuery,
      (false, true) => myFacesThumbnailsWithStatusQuery,
      (true, true) => myFacesThumbnailsFewestFirstWithStatusQuery,
    };
    final data = await _query(document, {'limit': limit, 'offset': offset});
    return (data['myFaceGroups'] as List<dynamic>? ?? const [])
        .map((e) => FaceGroup.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Names a person, or clears the name with null.
  ///
  /// Returns the label as the server stored it, rather than the one that was
  /// sent: the server is what the People tab will show next.
  Future<String?> setFaceGroupLabel(String faceGroupId, String? label) async {
    final data = await _mutate(setFaceGroupLabelMutation, {
      'faceGroupID': faceGroupId,
      'label': label,
    });

    final group = data['setFaceGroupLabel'] as Map<String, dynamic>?;
    return group?['label'] as String?;
  }

  /// Files [sourceFaceGroupIds] under [destinationFaceGroupId] and returns the
  /// name the destination carries afterwards.
  ///
  /// The sources cease to exist — which is as close as this server comes to
  /// deleting a person: there is no mutation for that.
  Future<String?> combineFaceGroups(
    String destinationFaceGroupId,
    List<String> sourceFaceGroupIds,
  ) async {
    final data = await _mutate(combineFaceGroupsMutation, {
      'destinationFaceGroupID': destinationFaceGroupId,
      'sourceFaceGroupIDs': sourceFaceGroupIds,
    });

    final group = data['combineFaceGroups'] as Map<String, dynamic>?;
    return group?['label'] as String?;
  }

  /// Matches the unnamed faces against the named ones again, returning how
  /// many were filed.
  Future<int> recognizeUnlabeledFaces() async {
    final data = await _mutate(recognizeUnlabeledFacesMutation);
    final faces = data['recognizeUnlabeledFaces'] as List<dynamic>?;

    return faces?.length ?? 0;
  }

  /// A person's photos, newest first. [withStatus] also asks whether each
  /// face is confirmed and waiting for review, which only a server with
  /// [Capability.faceVerification] understands.
  Future<List<PersonPhoto>> personPhotos(
    String faceGroupId, {
    bool withStatus = false,
  }) async {
    final data = await _query(
      withStatus ? singlePersonWithStatusQuery : singlePersonQuery,
      {'faceGroupID': faceGroupId},
    );
    final group = data['faceGroup'] as Map<String, dynamic>?;

    return personPhotosFrom(group);
  }

  /// Confirms every face on [mediaIds], or takes the confirmation back,
  /// returning how many faces the server changed.
  Future<int> setMediaFacesVerified(
    List<String> mediaIds, {
    required bool verified,
  }) async {
    final data = await _mutate(setMediaFacesVerifiedMutation, {
      'mediaIDs': mediaIds,
      'verified': verified,
    });
    return (data['setMediaFacesVerified'] as List<dynamic>?)?.length ?? 0;
  }

  /// Confirms [imageFaceIds], or takes the confirmation back, returning how
  /// many faces the server changed.
  Future<int> setImageFacesVerified(
    List<String> imageFaceIds, {
    required bool verified,
  }) async {
    final data = await _mutate(setImageFacesVerifiedMutation, {
      'imageFaceIDs': imageFaceIds,
      'verified': verified,
    });
    return (data['setImageFacesVerified'] as List<dynamic>?)?.length ?? 0;
  }

  /// Flags [imageFaceIds] for review, or clears the flag, returning how many
  /// faces the server changed. Only a server with
  /// [Capability.faceNeedsReview] has it.
  Future<int> setImageFacesNeedsReview(
    List<String> imageFaceIds, {
    required bool needsReview,
  }) async {
    final data = await _mutate(setImageFacesNeedsReviewMutation, {
      'imageFaceIDs': imageFaceIds,
      'needsReview': needsReview,
    });
    return (data['setImageFacesNeedsReview'] as List<dynamic>?)?.length ?? 0;
  }

  /// Files the unconfirmed faces of [faceGroupIds] again against the
  /// confirmed faces of everybody — or, with [dryRun], only says what that
  /// would do.
  Future<ReclassifyResult> reclassifyFaceGroups(
    List<String> faceGroupIds, {
    required bool dryRun,
  }) async {
    final data = await _mutate(
      reclassifyFaceGroupsMutation,
      {'faceGroupIDs': faceGroupIds, 'dryRun': dryRun},
      reclassifyTimeout,
    );
    final result = data['reclassifyFaceGroups'] as Map<String, dynamic>?;
    return result == null
        ? const ReclassifyResult()
        : ReclassifyResult.fromJson(result);
  }

  /// The ids of every unnamed group, in the server's order: most photos
  /// first.
  Future<List<String>> unlabeledFaceGroupIds() async {
    final data = await _query(faceGroupIdsQuery);
    return [
      for (final group in data['myFaceGroups'] as List<dynamic>? ?? const [])
        if (group is Map<String, dynamic> &&
            ((group['label'] as String?)?.trim() ?? '').isEmpty)
          group['id'].toString(),
    ];
  }

  /// The unconfirmed faces of [candidateGroupIds] that look most like
  /// [personId] — a dry run of the re-identification over those groups,
  /// narrowed to the faces it would hand to that person. Nothing changes.
  ///
  /// With the re-identification's long timeout: the server checks each group
  /// it is handed on its own, which takes it a while for a few hundred.
  Future<List<MergeFace>> facesMatching(
    String personId,
    List<String> candidateGroupIds,
  ) async {
    if (candidateGroupIds.isEmpty) return const [];
    final data = await _mutate(
      faceMatchesMutation,
      {'faceGroupIDs': candidateGroupIds},
      reclassifyTimeout,
    );
    return faceMatchesFrom(
      data['reclassifyFaceGroups'] as Map<String, dynamic>?,
      personId,
    );
  }

  /// Proposals to join unnamed groups whose faces look alike, largest first —
  /// or, unless [dryRun], merges every one of them, as the server works them
  /// out again at that moment, and returns what it merged.
  ///
  /// With the re-identification's long timeout: the server compares every
  /// unnamed face with every other.
  Future<List<MergeProposal>> mergeSimilarUnlabeledFaceGroups({
    required bool dryRun,
  }) async {
    final data = await _mutate(
      mergeSimilarUnlabeledFaceGroupsMutation,
      {'dryRun': dryRun},
      reclassifyTimeout,
    );
    return (data['mergeSimilarUnlabeledFaceGroups'] as List<dynamic>? ??
            const [])
        .whereType<Map<String, dynamic>>()
        .map(MergeProposal.fromJson)
        .toList();
  }

  /// One page of the photos with a face waiting for review, newest first.
  Future<List<MediaItem>> mediaNeedingReview({
    required int limit,
    required int offset,
  }) async {
    final data = await _query(mediaNeedingReviewQuery, {
      'limit': limit,
      'offset': offset,
    });
    return (data['myMediaNeedingReview'] as List<dynamic>? ?? const [])
        .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Files [imageFaceIds] under [destinationFaceGroupId] — the photos of one
  /// person that turned out to be someone else.
  ///
  /// Returns the destination's name afterwards, as merging does.
  ///
  /// Sent with the server's duplicate check turned off: a move by hand is the
  /// user's decision, made looking at the photo, and the same person really
  /// can be on one photo more than once — a sheet of passport photos, a
  /// mirror, a photographed album page. A server without that switch refuses
  /// the argument; the move then goes again without it, under that server's
  /// own check.
  Future<String?> moveImageFaces(
    List<String> imageFaceIds,
    String destinationFaceGroupId,
  ) async {
    final variables = {
      'imageFaceIDs': imageFaceIds,
      'destinationFaceGroupID': destinationFaceGroupId,
    };
    Map<String, dynamic> data;
    try {
      data = await _mutate(moveImageFacesAllowingDuplicatesMutation, variables);
    } on UnsupportedFieldException catch (error) {
      if (error.field != 'allowDuplicates') rethrow;
      data = await _mutate(moveImageFacesMutation, variables);
    }

    final group = data['moveImageFaces'] as Map<String, dynamic>?;
    return group?['label'] as String?;
  }

  /// Lifts [imageFaceIds] out into a face group of their own, and returns its
  /// id.
  ///
  /// **Never call this with an empty list.** The server treats it as a request
  /// rather than a mistake and creates an empty group — measured against a
  /// live instance, which answered with a brand new id.
  Future<String?> detachImageFaces(List<String> imageFaceIds) async {
    final data = await _mutate(detachImageFacesMutation, {
      'imageFaceIDs': imageFaceIds,
    });

    final group = data['detachImageFaces'] as Map<String, dynamic>?;
    return group?['id']?.toString();
  }

  Future<List<PlacesMarker>> mediaGeoJson() async {
    final data = await _query(mediaGeoJsonQuery);
    final raw = data['myMediaGeoJson'];
    if (raw == null) return const [];

    // The server returns the FeatureCollection as a JSON scalar, which may
    // arrive either already decoded or as an encoded string. A JSON scalar is
    // valid too, so the shape is checked rather than cast: a bare cast throws
    // a TypeError, which is not an ApiException and would reach the places
    // screen as a raw Dart error instead of a readable message.
    final Object? decoded;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        throw const ApiException(
          'The server returned map data that is not valid JSON.',
          problem: ApiProblem.invalidMapJson,
        );
      }
    } else {
      decoded = raw;
    }

    if (decoded is! Map<String, dynamic>) {
      throw const ApiException(
        'The server returned map data in an unexpected shape.',
        problem: ApiProblem.invalidMapShape,
      );
    }
    final geojson = decoded;

    return (geojson['features'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PlacesMarker.fromFeature)
        .whereType<PlacesMarker>()
        .toList();
  }

  Future<List<MediaItem>> mediaList(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final data = await _query(placesClusterDetailsQuery, {'ids': ids});
    return (data['mediaList'] as List<dynamic>? ?? const [])
        .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Like [mediaList], with when each was taken, to put them in order.
  Future<List<DatedMedia>> datedMediaList(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final data = await _query(placesPlaylistQuery, {'ids': ids});
    return [
      for (final json in (data['mediaList'] as List<dynamic>? ?? const [])
          .cast<Map<String, dynamic>>())
        (item: MediaItem.fromJson(json), shotAt: _shotAt(json)),
    ];
  }

  Future<MediaDetails> mediaDetails(String mediaId) async {
    final data = await _query(mediaDetailsQuery, {'mediaID': mediaId});
    final media = data['media'] as Map<String, dynamic>?;
    if (media == null) {
      throw const ApiException(
        'Media not found',
        problem: ApiProblem.mediaNotFound,
      );
    }
    return MediaDetails.fromJson(media);
  }

  /// The faces found on one photo, each with the person it is filed under —
  /// and with [withStatus], whether it is confirmed and waiting for review.
  Future<List<PhotoFace>> mediaFaces(
    String mediaId, {
    bool withStatus = false,
  }) async {
    final data = await _query(
      withStatus ? mediaFacesWithStatusQuery : mediaFacesQuery,
      {'mediaID': mediaId},
    );
    final media = data['media'] as Map<String, dynamic>?;
    if (media == null) {
      throw const ApiException(
        'Media not found',
        problem: ApiProblem.mediaNotFound,
      );
    }
    return (media['faces'] as List<dynamic>? ?? const [])
        .map((e) => PhotoFace.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Searches, with [limitMedia] and [limitAlbums] passed through as given.
  ///
  /// Null leaves them out and the server applies its own default of ten each;
  /// zero means unlimited. Neither is decided here — the caller knows whether
  /// the user set a limit.
  ///
  /// Albums are found by every word on its own: "Haus Kueche" finds
  /// "NebenKuechenkoch im Kellerhausflur", as the album tree's filter does.
  /// The server knows only one substring, so for more than one word it is
  /// asked for the albums with the longest of them, and those without all
  /// the others are dropped here — matched, like the server matches, against
  /// the title and the path. Photos are still found by the words as typed.
  Future<SearchResults> search(
    String query, {
    int? limitMedia,
    int? limitAlbums,
  }) async {
    final words = filterWords(query);
    if (words.length > 1) {
      return _searchWords(query, words, limitMedia, limitAlbums);
    }

    final data = await _query(mediaSearchQuery, {
      'query': query,
      'limitMedia': limitMedia,
      'limitAlbums': limitAlbums,
    });

    final search = data['search'] as Map<String, dynamic>?;
    if (search == null) return SearchResults(query: query);
    return SearchResults.fromJson(search);
  }

  /// The most album candidates a search for several words asks for: the
  /// ceiling a server with a bounded search applies anyway. The words left
  /// over are checked here, so the server must send every album with the
  /// longest one, not just the first few.
  static const maxAlbumCandidates = 1000;

  Future<SearchResults> _searchWords(
    String query,
    List<String> words,
    int? limitMedia,
    int? limitAlbums,
  ) async {
    final data = await _query(wordSearchQuery, {
      'query': query,
      'word': mostSelectiveWord(words),
      'limitMedia': limitMedia,
      'limitAlbums': maxAlbumCandidates,
    });
    return wordSearchResults(
      query: query,
      words: words,
      data: data,
      limitAlbums: limitAlbums,
    );
  }

  /// Every album [search] would find for [query] without a limit, up to
  /// [maxAlbumCandidates], each with its path. `truncated` when the server
  /// stopped there and may know more.
  Future<({List<FoundAlbum> albums, bool truncated})> albumsMatching(
    String query,
  ) async {
    final words = filterWords(query);
    if (words.isEmpty) return (albums: const <FoundAlbum>[], truncated: false);

    final data = await _query(albumsMatchingQuery, {
      // A single word goes out as typed, as [search] sends it.
      'query': words.length > 1 ? mostSelectiveWord(words) : query,
      'limitAlbums': maxAlbumCandidates,
    });
    final search = data['search'] as Map<String, dynamic>?;
    final albums = [
      for (final raw in search?['albums'] as List<dynamic>? ?? const [])
        FoundAlbum.fromJson(raw as Map<String, dynamic>),
    ];

    return (
      albums: [
        for (final album in albums)
          if (words.length == 1 ||
              matchesAllWords(words, [album.title, album.path]))
            album,
      ],
      truncated: albums.length >= maxAlbumCandidates,
    );
  }

  /// One page of an album's media in [order], and its sub-albums.
  Future<PlaylistPage> playlistPage({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    final data = await _query(playlistAlbumQuery, {
      'albumID': albumId,
      'limit': limit,
      'offset': offset,
      'order': order.argument,
    });
    final album = data['album'] as Map<String, dynamic>?;
    if (album == null) {
      throw const ApiException(
        'Album not found',
        problem: ApiProblem.albumNotFound,
      );
    }
    return PlaylistPage.fromJson(album);
  }

  /// Children of each album in [albumIds], keyed by album id.
  ///
  /// Ids are deduplicated before asking: a live instance echoes a repeated id
  /// as a repeated entry, so sending duplicates would pay for the same album
  /// twice and then overwrite one answer with the other.
  ///
  /// An album that is missing from the answer, or present with no children,
  /// both mean the same thing to the caller — the server filters out ids the
  /// user may not see, and a leaf simply has none. Both come back as an empty
  /// list rather than as an error.
  Future<Map<String, List<AlbumItem>>> albumTreeChildren(
    List<String> albumIds,
  ) async {
    final unique = albumIds.toSet().toList();
    if (unique.isEmpty) return {};

    final data = await _query(albumTreeChildrenQuery, {'albumIds': unique});
    final entries = data['albumTreeChildren'] as List<dynamic>? ?? const [];

    final result = {for (final id in unique) id: <AlbumItem>[]};

    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) continue;

      final id = entry['albumId']?.toString();
      if (id == null) continue;

      result[id] = (entry['children'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(AlbumItem.fromJson)
          .toList();
    }

    return result;
  }

  Future<List<ScannerJob>> scannerQueue() async {
    final data = await _query(scannerQueueStatusQuery);

    return (data['scannerQueueStatus'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ScannerJob.fromJson)
        .toList();
  }

  /// The queue in the newer shape — see [scannerQueueCountsQuery]. Only a
  /// server with `Capability.scannerQueueCounts` understands it.
  Future<ScannerQueue> scannerQueueWithCounts() async {
    final data = await _query(scannerQueueCountsQuery);
    final status = data['scannerQueueStatus'];
    return status is Map<String, dynamic>
        ? ScannerQueue.fromJson(status)
        : ScannerQueue.empty;
  }

  /// Queues [albumId] and its sub-albums, returning the server's message.
  ///
  /// Goes through [_mutate], so it is never retried automatically: the server
  /// deduplicates queued albums, but a repeated request still runs to
  /// completion, and a timeout says nothing about whether the first one was
  /// accepted. Waits for [scanAlbumTimeout].
  ///
  /// [onlyNewSubAlbums] scans the album's own media and takes in only the
  /// direct sub-directories that are not albums yet; only a server with
  /// [Capability.scanAlbumNewSubAlbums] understands it.
  Future<String?> scanAlbum(
    String albumId, {
    bool onlyNewSubAlbums = false,
  }) async {
    final data = await _mutate(
      onlyNewSubAlbums ? scanAlbumNewSubAlbumsMutation : scanAlbumMutation,
      {'albumId': albumId},
      scanAlbumTimeout,
    );
    final result = data['scanAlbum'] as Map<String, dynamic>?;

    if (result?['success'] != true) {
      final said = result?['message'] as String?;
      throw said == null
          ? const ApiException(
              'The server refused to start a scan',
              problem: ApiProblem.scanRefused,
            )
          : ApiException(said);
    }

    return result?['message'] as String?;
  }

  /// Reads the date taken and the EXIF data of [albumId]'s own media from
  /// their files again, and how many it read and how many it could not.
  ///
  /// Faces, favourites, shares and thumbnails stay as they are, and so do the
  /// media's ids. The server answers once it has been through every file, so
  /// this waits for [refreshAlbumMetadataTimeout]; like every mutation it is
  /// never retried on its own.
  Future<MetadataRefresh> refreshAlbumMetadata(String albumId) async {
    final data = await _mutate(
      refreshAlbumMetadataMutation,
      {'albumId': albumId},
      refreshAlbumMetadataTimeout,
    );
    final result = data['refreshAlbumMetadata'] as Map<String, dynamic>?;
    return (
      refreshed: (result?['refreshed'] as num?)?.toInt() ?? 0,
      failed: (result?['failed'] as num?)?.toInt() ?? 0,
    );
  }

  /// Cancels one album's job. False means there was nothing to cancel — which
  /// is the normal answer for an album whose sub-albums are the queued ones.
  Future<bool> cancelScanJob(String albumId) async {
    final data = await _mutate(cancelScanJobMutation, {'albumId': albumId});
    return data['cancelScanJob'] as bool? ?? false;
  }

  /// Cancels everything the user may cancel, returning how many jobs that was.
  Future<int> cancelAllScanJobs() async {
    final data = await _mutate(cancelAllScanJobsMutation);
    return data['cancelAllScanJobs'] as int? ?? 0;
  }

  /// Reads the preferences record.
  ///
  /// [withAlbumTree] asks for `showAlbumTree` as well, and may only be set
  /// when [Capability.albumTreePreference] says the server has it — otherwise
  /// the missing field fails the read of everything else too.
  Future<UserPreferences> userPreferences({bool withAlbumTree = false}) async {
    final data = await _query(
      userPreferencesQuery(withAlbumTree: withAlbumTree),
    );
    final preferences = data['myUserPreferences'] as Map<String, dynamic>?;
    if (preferences == null) return const UserPreferences();
    return UserPreferences.fromJson(preferences);
  }

  /// Writes the whole preferences record.
  ///
  /// Every field is always sent because the server replaces rather than
  /// patches: measured against a live instance, writing only the search limit
  /// reset a `language` of `English` to null. Callers therefore pass what they
  /// want the record to *be*, not what they want to change — which is also how
  /// the search limit is cleared, since a negative value is refused outright.
  ///
  /// [withAlbumTree] carries the same rule as on [userPreferences]: set it
  /// only for a server that has the field. Left unset, `showAlbumTree` is not
  /// part of the document at all, so the server keeps whatever it holds.
  Future<UserPreferences> changeUserPreferences({
    String? language,
    int? searchResultLimit,
    bool? showAlbumTree,
    bool withAlbumTree = false,
  }) async {
    final data = await _mutate(
      changeUserPreferencesMutation(withAlbumTree: withAlbumTree),
      {
        'language': language,
        'searchResultLimit': searchResultLimit,
        if (withAlbumTree) 'showAlbumTree': showAlbumTree,
      },
    );

    final preferences = data['changeUserPreferences'] as Map<String, dynamic>?;
    if (preferences == null) return const UserPreferences();
    return UserPreferences.fromJson(preferences);
  }

  Future<void> shareMedia(String mediaId) =>
      _mutate(shareMediaMutation, {'id': mediaId});

  Future<void> deleteShareToken(String token) =>
      _mutate(deleteShareTokenMutation, {'token': token});
}

/// The photos of one face group, newest first.
///
/// `faceGroup.imageFaces` takes no ordering argument, and the resolver hands
/// the database none either, so the server's order is the order the faces
/// happened to be detected in — meaningless to a reader and not guaranteed to
/// hold still between calls. Sorting has to happen here; it is affordable
/// because a person's faces are fetched in one unpaginated go.
///
/// **One tile per photo, however many faces it holds.** The detector can put
/// the same person in one photo twice; showing it twice would be a list that
/// claims more photos than there are, and a tick that leaves half of them
/// behind. The face ids travel together instead.
///
/// Separate from the client because there is no seam for faking a response.
@visibleForTesting
List<PersonPhoto> personPhotosFrom(Map<String, dynamic>? faceGroup) {
  final byMedia =
      <
        String,
        ({
          Map<String, dynamic> media,
          List<String> faces,
          List<bool> verified,
          List<bool> review,
        })
      >{};

  final faces = (faceGroup?['imageFaces'] as List<dynamic>? ?? const [])
      .whereType<Map<String, dynamic>>();

  for (final face in faces) {
    final media = face['media'];
    if (media is! Map<String, dynamic>) continue;

    final id = media['id']?.toString();
    if (id == null) continue;

    final entry = byMedia.putIfAbsent(
      id,
      () => (
        media: media,
        faces: <String>[],
        verified: <bool>[],
        review: <bool>[],
      ),
    );

    final faceId = face['id']?.toString();
    if (faceId != null) entry.faces.add(faceId);
    // Absent on a server that does not know about confirming: then nothing
    // is confirmed and nothing waits for review.
    entry.verified.add(face['verified'] == true);
    entry.review.add(face['needsReview'] == true);
  }

  final photos = byMedia.values.toList()
    ..sort((a, b) => _shotAt(b.media).compareTo(_shotAt(a.media)));

  return [
    for (final photo in photos)
      PersonPhoto(
        media: MediaItem.fromJson(photo.media),
        faceIds: List.unmodifiable(photo.faces),
        // A tile stands for all of the person's faces on the photo, so it is
        // confirmed only when all of them are, and up for review when any is.
        verified: photo.verified.every((v) => v),
        anyVerified: photo.verified.any((v) => v),
        needsReview: photo.review.any((r) => r),
      ),
  ];
}

/// A media item and when it was taken, for sorting only.
typedef DatedMedia = ({MediaItem item, DateTime shotAt});

/// When a photo was taken, for sorting only.
///
/// A photo the server dated not at all gets the year 0 rather than being
/// dropped or thrown over: it is still one of the photos asked for.
DateTime _shotAt(Map<String, dynamic> json) {
  final raw = json['date'];
  if (raw is! String) return DateTime.utc(0);
  return DateTime.tryParse(raw)?.toUtc() ?? DateTime.utc(0);
}

class AlbumPage {
  final String title;
  final List<MediaItem> media;
  final List<AlbumItem> subAlbums;

  const AlbumPage({
    required this.title,
    required this.media,
    required this.subAlbums,
  });
}
