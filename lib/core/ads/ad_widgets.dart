import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:nihongo_master/core/ads/ads_config.dart';
import 'package:nihongo_master/core/ads/ads_controller.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';

/// Adaptive banner. Renders nothing unless ads are on, the user is free, and
/// consent allows ad requests, so the layout never reserves empty space.
/// Where a banner sits: [main] above the bottom navigation (Home, Learn,
/// Dictionary), [examTab] above it on the Exam tab, [quizResult] on lesson
/// and exam results, [practiceResult] at the end of Anki, SSW practice and
/// Kaigo.
enum BannerAdPlacement { main, examTab, quizResult, practiceResult }

class AdBannerSlot extends ConsumerStatefulWidget {
  const AdBannerSlot({this.placement = BannerAdPlacement.main, super.key});

  final BannerAdPlacement placement;

  @override
  ConsumerState<AdBannerSlot> createState() => _AdBannerSlotState();
}

class _AdBannerSlotState extends ConsumerState<AdBannerSlot> {
  BannerAd? _ad;
  String? _unit;
  bool _loaded = false;
  int _width = 0;

  /// Failed loads in a row for the current unit and width. A failure (most
  /// often "no fill") waits 30 s, then 60 s, then 120 s; after
  /// [maxBannerFailures] this slot stops asking until it is rebuilt for
  /// another screen. Without this, every failure rebuilt the slot and asked
  /// again on the next frame, flooding AdMob with requests.
  int _failures = 0;
  Timer? _retry;

  Future<void> _load(String unit, int width) async {
    final same = _unit == unit && _width == width;
    if (same &&
        (_ad != null || _retry != null || _failures >= maxBannerFailures)) {
      return;
    }
    if (!same) {
      _failures = 0;
      _retry?.cancel();
      _retry = null;
    }
    unawaited(_ad?.dispose());
    _ad = null;
    _unit = unit;
    _width = width;
    _loaded = false;
    final size = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
      width,
    );
    if (!mounted || size == null) return;
    final ad = BannerAd(
      adUnitId: unit,
      size: size,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          if (mounted) setState(() => _loaded = true);
        },
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          if (!mounted) return;
          _failures++;
          if (_failures < maxBannerFailures) {
            _retry = Timer(bannerRetryDelay(_failures), () {
              _retry = null;
              if (mounted) setState(() {});
            });
          }
          setState(() {
            _ad = null;
            _loaded = false;
          });
        },
      ),
    );
    _ad = ad;
    await ad.load();
  }

  @override
  void dispose() {
    _retry?.cancel();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(adsReadyProvider).valueOrNull;
    final placement = switch (widget.placement) {
      BannerAdPlacement.main => config?.banner,
      BannerAdPlacement.examTab => config?.examTabBanner,
      BannerAdPlacement.quizResult => config?.quizResultBanner,
      BannerAdPlacement.practiceResult => config?.practiceResultBanner,
    };
    if (placement == null || !placement.usable) {
      _ad?.dispose();
      _ad = null;
      _unit = null;
      return const SizedBox.shrink();
    }
    final width = MediaQuery.sizeOf(context).width.truncate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(placement.unitId, width);
    });
    final ad = _ad;
    if (ad == null || !_loaded) return const SizedBox.shrink();
    return Semantics(
      label: 'Iklan'.localized(context),
      child: SizedBox(
        width: ad.size.width.toDouble(),
        height: ad.size.height.toDouble(),
        child: AdWidget(ad: ad),
      ),
    );
  }
}

/// How many failed banner loads in a row a slot tries before it gives up.
const maxBannerFailures = 4;

/// The wait before retrying a banner after its [failures]-th failure in a
/// row: 30 s, 60 s, 120 s.
Duration bannerRetryDelay(int failures) =>
    Duration(seconds: 30 * (1 << (failures - 1).clamp(0, 4)));

enum NativeAdPlacement { news, jobs, dictionary, newsArticle }

AdPlacementConfig? _nativePlacement(AdsConfig? config, NativeAdPlacement p) =>
    switch (p) {
      NativeAdPlacement.news => config?.newsNative,
      NativeAdPlacement.jobs => config?.jobsNative,
      NativeAdPlacement.dictionary => config?.dictionaryNative,
      NativeAdPlacement.newsArticle => config?.newsArticleNative,
    };

/// Native ad rendered with Google's template so it matches the card style.
/// It collapses to nothing until an ad has actually loaded.
///
/// The ad is only requested once the slot is on screen or about to be
/// (within [nativePreloadDistance] of the visible area), and a loaded ad is
/// kept alive while its list scrolls, so it is not thrown away and asked for
/// again. Requesting ads for slots nobody reaches lowers the show rate.
class NativeAdSlot extends ConsumerStatefulWidget {
  const NativeAdSlot({required this.placement, super.key});

  final NativeAdPlacement placement;

  @override
  ConsumerState<NativeAdSlot> createState() => _NativeAdSlotState();
}

class _NativeAdSlotState extends ConsumerState<NativeAdSlot>
    with AutomaticKeepAliveClientMixin {
  NativeAd? _ad;
  bool _loaded = false;
  bool _requested = false;
  ScrollPosition? _position;
  String? _pendingUnit;

  @override
  bool get wantKeepAlive => _loaded;

  /// Whether the slot is within [nativePreloadDistance] of the screen.
  bool _nearScreen() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final top = box.localToGlobal(Offset.zero).dy;
    final height = MediaQuery.sizeOf(context).height;
    return top < height + nativePreloadDistance &&
        top + box.size.height > -nativePreloadDistance;
  }

  void _maybeLoad(String unit) {
    if (_requested || !mounted) return;
    if (_nearScreen()) {
      _stopWatching();
      _load(unit);
      return;
    }
    // Off screen: try again when the list scrolls.
    _pendingUnit = unit;
    final position = Scrollable.maybeOf(context)?.position;
    if (position != null && position != _position) {
      _stopWatching();
      _position = position..addListener(_onScroll);
    }
  }

  void _onScroll() {
    final unit = _pendingUnit;
    if (unit != null) _maybeLoad(unit);
  }

  void _stopWatching() {
    _position?.removeListener(_onScroll);
    _position = null;
  }

  void _load(String unit) {
    if (_requested) return;
    _requested = true;
    final scheme = Theme.of(context).colorScheme;
    final ad = NativeAd(
      adUnitId: unit,
      request: const AdRequest(),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.medium,
        mainBackgroundColor: scheme.surface,
        cornerRadius: 12,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: scheme.onPrimary,
          backgroundColor: scheme.primary,
          style: NativeTemplateFontStyle.bold,
        ),
        primaryTextStyle: NativeTemplateTextStyle(textColor: scheme.onSurface),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: scheme.onSurfaceVariant,
        ),
      ),
      listener: NativeAdListener(
        onAdLoaded: (_) {
          if (!mounted) return;
          setState(() => _loaded = true);
          updateKeepAlive();
        },
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          if (mounted) setState(() => _ad = null);
        },
      ),
    );
    _ad = ad;
    ad.load();
  }

  @override
  void dispose() {
    _stopWatching();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final config = ref.watch(adsReadyProvider).valueOrNull;
    final placement = _nativePlacement(config, widget.placement);
    if (placement == null || !placement.usable) {
      return const SizedBox.shrink();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeLoad(placement.unitId);
    });
    final ad = _ad;
    if (ad == null || !_loaded) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Semantics(
        label: 'Iklan'.localized(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 320, maxHeight: 360),
          child: AdWidget(ad: ad),
        ),
      ),
    );
  }
}

/// How far outside the screen a native slot starts loading, so the ad is
/// ready by the time it scrolls in.
const nativePreloadDistance = 300.0;

/// Returns the native ad spacing for a list, or 0 when ads are not active.
int nativeAdEvery(WidgetRef ref, NativeAdPlacement placement) {
  final config = ref.watch(adsReadyProvider).valueOrNull;
  final p = _nativePlacement(config, placement);
  if (p == null || !p.usable || p.every < 3) return 0;
  return p.every;
}
