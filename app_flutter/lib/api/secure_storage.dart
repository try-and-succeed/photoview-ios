import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secure storage shared by everything that keeps credentials.
///
/// Two plugin defaults are deliberately overridden so that saved sign-ins
/// survive app updates:
///
/// `resetOnError` defaults to true, which — in the plugin's own words —
/// "will PERMANENTLY erase the data when an error occurs". That includes
/// transient failures such as the Android Keystore not being ready yet
/// shortly after boot, so a single hiccup would throw away every remembered
/// server. Errors are surfaced and handled by the callers instead.
///
/// `migrateWithBackup` keeps a recoverable copy while the plugin re-encrypts
/// data after an algorithm change, so an upgrade interrupted part-way through
/// can still be recovered.
const photoviewSecureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(resetOnError: false, migrateWithBackup: true),
);

/// Whether everything stored can be read right now.
Future<bool> secureStorageWorks() async {
  try {
    await photoviewSecureStorage.readAll();
    return true;
  } catch (_) {
    return false;
  }
}

/// Deletes everything stored, and the key it was encrypted with.
///
/// The way out when the key is lost for good — data restored from a backup
/// comes without it — and every call fails from then on. Only for a user who
/// asked for it. `resetOnError` is what lets the plugin start over with a new
/// key; without it, even deleting fails.
Future<void> resetSecureStorage() => const FlutterSecureStorage(
  aOptions: AndroidOptions(resetOnError: true, migrateWithBackup: true),
).deleteAll();
