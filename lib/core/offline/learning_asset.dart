import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/offline/download_preferences.dart';
import 'package:nihongo_master/core/offline/learning_cache.dart';
import 'package:nihongo_master/core/offline/network_status.dart';
import 'package:nihongo_master/core/offline/offline_providers.dart';

/// Session memory for learning illustrations.
///
/// [learningAssetProvider] is auto-disposed when a list item scrolls away, so
/// without this every item that scrolls back would pass through a loading
/// frame and decode new bytes — the image visibly flashes. Returning the same
/// [Uint8List] instance also keeps Flutter's ImageCache key stable.
abstract final class LearningAssetMemory {
  static const _maxBytes = 48 * 1024 * 1024;
  static final _entries = <String, Uint8List>{};
  static final _failed = <String>{};
  static var _bytes = 0;

  static Uint8List? read(String url) {
    final bytes = _entries.remove(url);
    if (bytes != null) _entries[url] = bytes; // most recently used last
    return bytes;
  }

  static void write(String url, Uint8List bytes) {
    final previous = _entries.remove(url);
    if (previous != null) _bytes -= previous.length;
    _entries[url] = bytes;
    _bytes += bytes.length;
    _failed.remove(url);
    while (_bytes > _maxBytes && _entries.length > 1) {
      final oldest = _entries.keys.first;
      _bytes -= _entries.remove(oldest)!.length;
    }
  }

  /// Whether a download of [url] failed during this session (for example a
  /// CDN answering 403), so callers can go straight to their fallback URL.
  static bool hasFailed(String url) => _failed.contains(url);

  static void markFailed(String url) => _failed.add(url);

  @visibleForTesting
  static void clear() {
    _entries.clear();
    _failed.clear();
    _bytes = 0;
  }
}

/// Only public learning illustrations use this cache. Profile photos and manga
/// pages must not be placed in the shared illustration namespace.
final learningAssetProvider = FutureProvider.autoDispose.family<Uint8List?, String>((
  ref,
  url,
) async {
  final remembered = LearningAssetMemory.read(url);
  if (remembered != null) return remembered;
  final offline = ref.watch(offlineProvider);
  final unmetered = ref.watch(unmeteredConnectionProvider);
  final allowLarge = ref.watch(allowLargeMobileDownloadsProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  PersistentLearningCache? cache;
  CachedAsset? saved;
  try {
    final openedCache = await ref.watch(learningCacheProvider.future);
    cache = openedCache;
    saved = await openedCache.readAsset(userId: guestCacheAccountId, url: url);
  } on Object {
    // Secure storage/cache availability must not block online illustrations.
  }
  if (disposed) return null;
  if (offline) return _remember(url, saved?.bytes);

  final cancel = CancelToken();
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 8),
    ),
  );
  ref.onDispose(() {
    cancel.cancel();
    dio.close(force: true);
  });

  Future<Uint8List?> fetch() async {
    try {
      // A single small illustration is allowed on mobile data. Large images
      // stop early unless Wi-Fi or the explicit mobile-download setting allows.
      final maxBytes = unmetered || allowLarge ? 4 * 1024 * 1024 : 512 * 1024;
      final response = await dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
        cancelToken: cancel,
        onReceiveProgress: (received, total) {
          if (received > maxBytes || total > maxBytes) {
            cancel.cancel('Menunggu Wi-Fi untuk gambar besar.');
          }
        },
      );
      final raw = response.data;
      if (raw == null || raw.length > maxBytes) return saved?.bytes;
      final bytes = Uint8List.fromList(raw);
      LearningAssetMemory.write(url, bytes);
      try {
        await cache?.writeAsset(
          userId: guestCacheAccountId,
          url: url,
          bytes: bytes,
          contentType: response.headers.value('content-type') ?? 'image/webp',
        );
      } on Object {
        // Still display the successfully fetched illustration.
      }
      return bytes;
    } on Object catch (error) {
      // A size-limit cancel is a choice, not a broken URL; anything else (403,
      // DNS, timeout) lets the widget skip straight to its fallback next time.
      if (saved == null &&
          !(error is DioException && CancelToken.isCancel(error))) {
        LearningAssetMemory.markFailed(url);
      }
      return saved?.bytes;
    }
  }

  if (saved != null) {
    if (unmetered &&
        DateTime.now().difference(saved.updatedAt) > learningCacheFreshness) {
      unawaited(fetch());
    }
    return _remember(url, saved.bytes);
  }
  return fetch();
});

Uint8List? _remember(String url, Uint8List? bytes) {
  if (bytes != null) LearningAssetMemory.write(url, bytes);
  return bytes;
}
