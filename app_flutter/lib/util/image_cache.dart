import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../api/media_files.dart';

/// Drops cached thumbnails so media from a previous session cannot surface
/// after signing out or switching instances.
Future<void> clearImageCache() async {
  await DefaultCacheManager().emptyCache();
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

/// Everything of a session that lies in temporary files: the thumbnails, and
/// the originals fetched to be shared.
///
/// Only for a session that ends. A sync running on would lose the file it is
/// just fetching, so clearing the image cache in the settings leaves those.
Future<void> clearSessionFiles() async {
  try {
    await clearDownloads();
  } finally {
    await clearImageCache();
  }
}
