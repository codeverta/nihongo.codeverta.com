import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/core/network/dio_client.dart';
import 'package:nihongo_master/core/network/remote_asset_image.dart';
import 'package:nihongo_master/core/offline/learning_asset.dart';

const _api = 'http://api.test/v1';
const _asset = 'assets/images/reading/story-01.webp';
const _cdn = 'https://cdn.test/assets/images/reading/story-01.webp';
const _origin = 'http://api.test/assets/images/reading/story-01.webp';

Widget _app(List<String> requested) => ProviderScope(
  overrides: [
    apiBaseUrlProvider.overrideWithValue(_api),
    learningAssetProvider.overrideWith((ref, url) async {
      requested.add(url);
      return null;
    }),
  ],
  child: const MaterialApp(
    home: RemoteAssetImage(asset: _asset, url: _cdn, persistOffline: true),
  ),
);

void main() {
  tearDown(LearningAssetMemory.clear);

  testWidgets('remembered bytes paint on the first frame', (tester) async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    LearningAssetMemory.write(_cdn, bytes);
    final requested = <String>[];

    await tester.pumpWidget(_app(requested));

    // No loading frame and no provider request: the scrolled-back item paints
    // the same bytes instance, so the image cache does not decode it again.
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as MemoryImage).bytes, same(bytes));
    expect(image.gaplessPlayback, isTrue);
    expect(requested, isEmpty);
  });

  testWidgets('a CDN URL that failed goes straight to the API copy', (
    tester,
  ) async {
    LearningAssetMemory.markFailed(_cdn);
    final requested = <String>[];

    await tester.pumpWidget(_app(requested));
    await tester.pump();

    expect(requested, [_origin]);
  });

  test('memory evicts least recently used entries over its budget', () {
    LearningAssetMemory.write('a', Uint8List(30 * 1024 * 1024));
    LearningAssetMemory.write('b', Uint8List(30 * 1024 * 1024));
    expect(LearningAssetMemory.read('a'), isNull);
    expect(LearningAssetMemory.read('b'), isNotNull);
  });
}
