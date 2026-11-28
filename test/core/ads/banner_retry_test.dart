import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/core/ads/ad_widgets.dart';

void main() {
  test('a failed banner waits longer each time and then gives up', () {
    expect(bannerRetryDelay(1), const Duration(seconds: 30));
    expect(bannerRetryDelay(2), const Duration(seconds: 60));
    expect(bannerRetryDelay(3), const Duration(seconds: 120));
    // Four failures in a row stop the slot: at most 4 requests per screen
    // instead of one per frame.
    expect(maxBannerFailures, 4);
  });
}
