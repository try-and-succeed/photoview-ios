import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/media_order.dart';
import 'search_limit.dart' show settingsStoreProvider;

export '../api/media_order.dart';

/// The chosen order of the media inside an album, kept on the device like the
/// other display preferences.
class MediaOrderNotifier extends AsyncNotifier<MediaOrder> {
  @override
  Future<MediaOrder> build() async =>
      MediaOrder.byName(await ref.read(settingsStoreProvider).mediaOrder()) ??
      MediaOrder.dateShotAscending;

  Future<void> choose(MediaOrder order) async {
    state = AsyncData(order);
    await ref.read(settingsStoreProvider).setMediaOrder(order.name);
  }
}

final mediaOrderProvider =
    AsyncNotifierProvider<MediaOrderNotifier, MediaOrder>(
      MediaOrderNotifier.new,
    );
