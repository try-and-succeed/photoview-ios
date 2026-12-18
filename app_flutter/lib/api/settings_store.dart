import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secure_storage.dart';
import 'session.dart' show StorageUnavailable;

/// Settings the app keeps on the device, per server account.
///
/// Exists so a preference the server cannot store still works: an instance
/// without `searchResultLimit` would otherwise mean the setting is simply
/// unavailable, which the user experiences as the app being worse against
/// their server rather than as a server that is behind. Kept per account
/// rather than globally, because the same person may want a small limit on a
/// slow instance and none on a fast one.
///
/// Stored in the same secure storage as the sign-ins purely to share the
/// update-safe configuration; none of this is secret.
class SettingsStore {
  static const _key = 'device-settings';

  /// The app language, under a key of its own: it belongs to the device, not
  /// to any server account, so it stays out of the per-account record.
  static const _languageKey = 'app-language';

  /// The slideshow interval, on the device for the same reason.
  static const _slideshowKey = 'slideshow-seconds';

  /// How named people are ordered, likewise a display preference.
  static const _peopleOrderKey = 'people-order';

  /// How albums are ordered, likewise a display preference.
  static const _albumOrderKey = 'album-order';

  /// How the media inside an album are ordered, likewise.
  static const _mediaOrderKey = 'media-order';

  /// Tiles or a list of file names, likewise a display preference.
  static const _mediaLayoutKey = 'media-layout';

  final FlutterSecureStorage _storage;

  SettingsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? photoviewSecureStorage;

  /// The app language the user chose, as a code like `de` or `zh_TW`; null
  /// means "follow the device", also when the setting cannot be read — the
  /// app is then merely in the device language.
  Future<String?> appLanguage() async {
    try {
      return await _storage.read(key: _languageKey);
    } catch (_) {
      return null;
    }
  }

  /// Stores the chosen language [code]; null goes back to the device language.
  Future<void> setAppLanguage(String? code) => code == null
      ? _storage.delete(key: _languageKey)
      : _storage.write(key: _languageKey, value: code);

  /// How long a slideshow rests on each picture, in seconds; null means the
  /// app's own default.
  ///
  /// On the device rather than per account, like the language: it says how
  /// this person likes to look at pictures, not something about a server. A
  /// stored value that is not a positive number counts as nothing stored.
  Future<int?> slideshowSeconds() async {
    final String? raw;
    try {
      raw = await _storage.read(key: _slideshowKey);
    } catch (_) {
      return null;
    }

    final seconds = raw == null ? null : int.tryParse(raw);
    return seconds != null && seconds > 0 ? seconds : null;
  }

  /// Stores [seconds]; null goes back to the default.
  Future<void> setSlideshowSeconds(int? seconds) => seconds == null
      ? _storage.delete(key: _slideshowKey)
      : _storage.write(key: _slideshowKey, value: '$seconds');

  /// How named people are ordered, as the name of the chosen option; null
  /// means the app's default. Unreadable storage reads as null, which costs
  /// nothing but the default order.
  Future<String?> peopleOrder() async {
    try {
      return await _storage.read(key: _peopleOrderKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setPeopleOrder(String? order) => order == null
      ? _storage.delete(key: _peopleOrderKey)
      : _storage.write(key: _peopleOrderKey, value: order);

  /// How albums are ordered, as the name of the chosen option; null means the
  /// app's default. Unreadable storage reads as null, which costs nothing but
  /// the default order.
  Future<String?> albumOrder() async {
    try {
      return await _storage.read(key: _albumOrderKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setAlbumOrder(String? order) => order == null
      ? _storage.delete(key: _albumOrderKey)
      : _storage.write(key: _albumOrderKey, value: order);

  /// How the media inside an album are ordered, as the name of the chosen
  /// option; null means the app's default. Unreadable storage reads as null.
  Future<String?> mediaOrder() async {
    try {
      return await _storage.read(key: _mediaOrderKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setMediaOrder(String? order) => order == null
      ? _storage.delete(key: _mediaOrderKey)
      : _storage.write(key: _mediaOrderKey, value: order);

  /// Whether photos are shown as tiles or as a list with their file names,
  /// as the name of the chosen option; null means tiles. Unreadable storage
  /// reads as null, which costs nothing but the default.
  Future<String?> mediaLayout() async {
    try {
      return await _storage.read(key: _mediaLayoutKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setMediaLayout(String? layout) => layout == null
      ? _storage.delete(key: _mediaLayoutKey)
      : _storage.write(key: _mediaLayoutKey, value: layout);

  /// The locally stored search limit for [serverId], or null if none is set.
  Future<int?> searchResultLimit(String serverId) async {
    final all = await _readAll();
    final entry = all[serverId];
    if (entry is! Map<String, dynamic>) return null;

    final value = entry['searchResultLimit'];
    return value is int ? value : null;
  }

  /// Stores [limit] for [serverId]; null removes it.
  ///
  /// Throws [StorageUnavailable] rather than writing if the existing settings
  /// cannot be read: a write rebuilds the whole record, so treating a failed
  /// read as "nothing stored" would discard every other server's settings.
  ///
  /// Runs after any change already under way. Every account shares one
  /// record, so two changes that each read it and write it back would keep
  /// only the last one's view — and lose the other account's setting.
  Future<void> setSearchResultLimit(String serverId, int? limit) =>
      _serialized(() => _setEntry(serverId, 'searchResultLimit', limit));

  /// The merge proposals the user turned down on [serverId], each as
  /// `MergeProposal.signature`. Per account, because group ids are. An
  /// unreadable record reads as none, which only shows them again.
  Future<Set<String>> rejectedMergeProposals(String serverId) async {
    final entry = (await _readAll())[serverId];
    if (entry is! Map<String, dynamic>) return {};

    final value = entry['rejectedMergeProposals'];
    return value is List ? {...value.whereType<String>()} : {};
  }

  /// Stores [signatures] for [serverId]; an empty set removes the entry.
  /// Throws [StorageUnavailable] like [setSearchResultLimit].
  Future<void> setRejectedMergeProposals(
    String serverId,
    Set<String> signatures,
  ) => _serialized(
    () => _setEntry(
      serverId,
      'rejectedMergeProposals',
      signatures.isEmpty ? null : (signatures.toList()..sort()),
    ),
  );

  /// The album and folder pairs for copying files onto the phone that were
  /// made on [serverId], as their JSON records. Per account, because album
  /// ids are.
  ///
  /// Throws [StorageUnavailable] when they cannot be read, unlike the
  /// settings above: the next pair saved is written together with the ones
  /// read here, so reading none by mistake would discard them all.
  Future<List<Object?>> syncPairs(String serverId) async {
    final entry = (await _readAllForWrite())[serverId];
    if (entry is! Map<String, dynamic>) return const [];

    final value = entry['syncPairs'];
    return value is List ? value : const [];
  }

  /// Stores [pairs] for [serverId]; an empty list removes the entry. Throws
  /// [StorageUnavailable] like [setSearchResultLimit].
  Future<void> setSyncPairs(String serverId, List<Object?> pairs) =>
      _serialized(
        () => _setEntry(serverId, 'syncPairs', pairs.isEmpty ? null : pairs),
      );

  /// The end of the queue of changes. Static because every instance shares
  /// the same storage record.
  static Future<void> _queue = Future.value();

  /// Runs [action] after every change queued before it. A failing change
  /// still releases the queue; its caller hears about the failure.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Sets one value of [serverId]'s record, keeping the rest of it and every
  /// other account's; null removes it.
  Future<void> _setEntry(String serverId, String key, Object? value) async {
    final all = await _readAllForWrite();
    final entry = all[serverId];
    final updated = <String, dynamic>{
      if (entry is Map<String, dynamic>) ...entry,
    };

    if (value == null) {
      updated.remove(key);
    } else {
      updated[key] = value;
    }

    if (updated.isEmpty) {
      all.remove(serverId);
    } else {
      all[serverId] = updated;
    }

    if (all.isEmpty) {
      await _storage.delete(key: _key);
      return;
    }

    await _storage.write(key: _key, value: jsonEncode(all));
  }

  /// For reading only: a failure degrades to "nothing set", which costs no
  /// more than the default limit.
  Future<Map<String, dynamic>> _readAll() async {
    try {
      return await _readAllForWrite();
    } catch (_) {
      return {};
    }
  }

  /// For the write path: reports a read failure instead of hiding it.
  Future<Map<String, dynamic>> _readAllForWrite() async {
    final String? raw;
    try {
      raw = await _storage.read(key: _key);
    } catch (error) {
      throw StorageUnavailable(error);
    }

    if (raw == null || raw.isEmpty) return {};

    // A record that is not valid JSON counts as empty, exactly like one that
    // decodes to the wrong shape. The refusal above protects settings that
    // might still be read on another attempt; nothing will ever be read out
    // of this, and refusing would make the setting unsavable for good.
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } on FormatException {
      return {};
    }
  }
}
