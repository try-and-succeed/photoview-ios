import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/capabilities.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/capabilities.dart';
import 'package:photoview/state/scanner.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

class _FixedAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _session;
}

const _running = ScannerJob(
  albumId: '1',
  albumTitle: '1988',
  status: ScannerJobStatus.running,
);
const _queued = ScannerJob(
  albumId: '2',
  albumTitle: '1989',
  status: ScannerJobStatus.queued,
);

/// A server whose queue comes in one shape, refusing the other the way a
/// real one does.
class _ShapedClient extends PhotoviewClient {
  _ShapedClient({required this.counts}) : super(_session);

  /// The newer shape — an object with counts — rather than a list.
  final bool counts;
  final asked = <String>[];

  @override
  Future<List<ScannerJob>> scannerQueue() async {
    asked.add('list');
    if (counts) {
      throw UnsupportedFieldException(
        field: 'status',
        type: 'ScannerQueueStatus',
      );
    }
    return const [_running, _queued];
  }

  @override
  Future<ScannerQueue> scannerQueueWithCounts() async {
    asked.add('counts');
    if (!counts) {
      throw UnsupportedFieldException(
        // The first field of the request that the job type lacks.
        field: 'jobs',
        type: 'ScannerQueueItem',
      );
    }
    // The first of 2,200 waiting jobs listed, the rest only counted.
    return const ScannerQueue(
      jobs: [_running, _queued],
      running: 1,
      queued: 2200,
    );
  }
}

void main() {
  // The notifier installs an AppLifecycleListener, which needs a binding.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<(ScannerState, _ShapedClient)> read({
    required bool serverHasCounts,
    required CapabilityState countsKnownAs,
  }) async {
    final client = _ShapedClient(counts: serverHasCounts);
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_FixedAuth.new),
        clientProvider.overrideWithValue(client),
        serverCapabilitiesProvider.overrideWith(
          (ref) async => ServerCapabilities({
            Capability.scanner: CapabilityState.supported,
            Capability.scannerQueueCounts: countsKnownAs,
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authProvider.future);
    await container.read(serverCapabilitiesProvider.future);

    container.listen(scannerProvider, (_, _) {});
    await pumpEventQueue();
    return (container.read(scannerProvider), client);
  }

  test('reads the newer shape, with the counts of what it leaves out', () async {
    final (state, client) = await read(
      serverHasCounts: true,
      countsKnownAs: CapabilityState.supported,
    );

    expect(client.asked.first, 'counts');
    expect(state.error, isNull);
    expect(state.jobs, hasLength(2));
    expect(state.runningCount, 1);
    expect(state.queuedCount, 2200);
    expect(state.unlistedCount, 2199);
  });

  test('reads the older shape, counting the list itself', () async {
    final (state, client) = await read(
      serverHasCounts: false,
      countsKnownAs: CapabilityState.unsupported,
    );

    expect(client.asked, ['list']);
    expect(state.runningCount, 1);
    expect(state.queuedCount, 1);
    expect(state.unlistedCount, 0);
  });

  test('a server updated since its features were stored still shows its '
      'queue', () async {
    // Stored as listing its jobs, as photoview.lan was until it was updated:
    // the list's refusal shows it has the newer shape now.
    final (state, client) = await read(
      serverHasCounts: true,
      countsKnownAs: CapabilityState.unsupported,
    );

    expect(client.asked.take(2), ['list', 'counts']);
    expect(state.error, isNull);
    expect(state.queuedCount, 2200);
  });

  test('and so does one that went back to the older shape', () async {
    final (state, client) = await read(
      serverHasCounts: false,
      countsKnownAs: CapabilityState.supported,
    );

    expect(client.asked.take(2), ['counts', 'list']);
    expect(state.error, isNull);
    expect(state.jobs, hasLength(2));
  });
}
