import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/trusted_certificates.dart';

/// Only its bytes matter: they are what the fingerprint is taken of.
class _Certificate implements X509Certificate {
  _Certificate(int seed) : der = Uint8List.fromList([seed]);

  @override
  final Uint8List der;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final first = _Certificate(1);
  final second = _Certificate(2);

  TrustedCertificate described(X509Certificate certificate, int port) =>
      TrustedCertificate(
        host: 'nas',
        port: port,
        sha256: certificateFingerprint(certificate),
        subject: 's',
        issuer: 'i',
        validFrom: DateTime(2026),
        validTo: DateTime(2027),
      );

  Future<TrustedCertificateStore> stored([String? raw]) async {
    FlutterSecureStorage.setMockInitialValues({'trusted-certificates': ?raw});
    final store = TrustedCertificateStore();
    await store.load();
    return store;
  }

  test('two servers on one host keep a certificate each', () async {
    final store = await stored();
    await store.trust(described(first, 443));
    await store.trust(described(second, 8443));

    final reloaded = TrustedCertificateStore();
    await reloaded.load();
    for (final s in [store, reloaded]) {
      expect(s.isTrusted(first, 'nas', 443), isTrue);
      expect(s.isTrusted(second, 'nas', 8443), isTrue);
      expect(s.isTrusted(first, 'nas', 8443), isFalse);
    }
  });

  test('one accepted before ports were kept still holds', () async {
    final store = await stored('nas=${certificateFingerprint(first)}');

    expect(store.isTrusted(first, 'nas', 8443), isTrue);
    expect(store.isTrusted(second, 'nas', 8443), isFalse);
    expect(store.pinnedFor(described(second, 8443)), isNotNull);
  });

  test('and is gone once a new one is accepted for that host', () async {
    // Otherwise the replaced certificate would go on being trusted.
    final store = await stored('nas=${certificateFingerprint(first)}');
    await store.trust(described(second, 8443));

    expect(store.isTrusted(second, 'nas', 8443), isTrue);
    expect(store.isTrusted(first, 'nas', 8443), isFalse);
  });
}
