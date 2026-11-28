import 'package:flutter/material.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/theme/app_theme.dart';
import 'package:nihongo_master/features/map/domain/map_models.dart';
import 'package:nihongo_master/features/map/domain/prefecture_living.dart';
import 'package:nihongo_master/features/map/presentation/map_labels.dart';

/// Lowercases and drops spaces, dashes and long-vowel marks so "fushimi
/// inari", "Fushimi-Inari" and "fushimiinari" all match.
String normalizeMapQuery(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[\s\-‐・ー･_.,]+'), '')
    .replaceAll(RegExp('[āâ]'), 'a')
    .replaceAll(RegExp('[ūû]'), 'u')
    .replaceAll(RegExp('[ōô]'), 'o')
    .replaceAll(RegExp('[ēê]'), 'e')
    .replaceAll(RegExp('[īî]'), 'i');

bool _matches(String query, Iterable<String> fields) =>
    query.isEmpty ||
    fields.any((field) => normalizeMapQuery(field).contains(query));

/// Spots that pass the category filter and match [query] by name (Indonesian,
/// English, Japanese, reading), category label or prefecture name.
List<MapSpot> searchMapSpots(
  List<MapSpot> spots, {
  required String query,
  required Set<String> categories,
  required String lang,
  JapanGeometry? geometry,
  String Function(String category)? categoryName,
}) {
  final q = normalizeMapQuery(query);
  return [
    for (final spot in spots)
      if (categories.contains(spot.category) &&
          _matches(q, [
            spot.nameFor(lang),
            ...spot.name.values,
            spot.nameJa,
            spot.reading,
            if (categoryName != null) categoryName(spot.category),
            if (geometry?.byCode(spot.prefecture) case final p?) ...[
              p.name,
              p.nameJa,
            ],
          ]))
        spot,
  ];
}

/// Prefectures matching [query] by name, Japanese name or capital.
List<PrefectureShape> searchPrefectures(
  List<PrefectureShape> prefectures,
  String query,
) {
  final q = normalizeMapQuery(query);
  final result = [
    for (final p in prefectures)
      if (_matches(q, [p.name, p.nameJa, p.capitalName])) p,
  ]..sort((a, b) => a.code.compareTo(b.code));
  return result;
}

enum MapListTab { spots, prefectures }

/// The map's data as searchable lists: places and prefectures.
class MapListView extends StatelessWidget {
  const MapListView({
    required this.tab,
    required this.onTab,
    required this.spots,
    required this.prefectures,
    required this.geometry,
    required this.counts,
    required this.showJobs,
    required this.living,
    required this.allSpots,
    required this.query,
    required this.onSpot,
    required this.onPrefecture,
    super.key,
  });

  final MapListTab tab;
  final ValueChanged<MapListTab> onTab;

  /// Already filtered by layer, category and search.
  final List<MapSpot> spots;
  final List<PrefectureShape> prefectures;
  final JapanGeometry? geometry;
  final JobCounts counts;
  final bool showJobs;
  final PrefectureLivingData? living;

  /// Every spot, to count places per prefecture.
  final List<MapSpot> allSpots;
  final String query;
  final ValueChanged<MapSpot> onSpot;
  final ValueChanged<PrefectureShape> onPrefecture;

  @override
  Widget build(BuildContext context) {
    final items = tab == MapListTab.spots ? spots.length : prefectures.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<MapListTab>(
              key: const Key('map-list-tabs'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: MapListTab.spots,
                  icon: const Icon(Icons.place_rounded, size: 18),
                  label: Text(
                    '${'Tempat'.localized(context)} (${spots.length})',
                  ),
                ),
                ButtonSegment(
                  value: MapListTab.prefectures,
                  icon: const Icon(Icons.map_rounded, size: 18),
                  label: Text(
                    '${'Prefektur'.localized(context)} (${prefectures.length})',
                  ),
                ),
              ],
              selected: {tab},
              onSelectionChanged: (value) => onTab(value.first),
            ),
          ),
        ),
        Expanded(
          child: items == 0
              ? _Empty(query: query, tab: tab)
              : tab == MapListTab.spots
              ? ListView.separated(
                  key: const Key('map-list-spots'),
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                  itemCount: spots.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) => _SpotTile(
                    spot: spots[i],
                    prefecture: geometry?.byCode(spots[i].prefecture),
                    onTap: () => onSpot(spots[i]),
                  ),
                )
              : ListView.separated(
                  key: const Key('map-list-prefectures'),
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                  itemCount: prefectures.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final p = prefectures[i];
                    return _PrefectureTile(
                      prefecture: p,
                      spotCount: allSpots
                          .where((s) => s.prefecture == p.code)
                          .length,
                      jobCount: showJobs ? counts[p.code] : null,
                      wage: living?.prefectures[p.code]?.minimumWage,
                      onTap: () => onPrefecture(p),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _SpotTile extends StatelessWidget {
  const _SpotTile({
    required this.spot,
    required this.prefecture,
    required this.onTap,
  });

  final MapSpot spot;
  final PrefectureShape? prefecture;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = categoryColor(spot.category);
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: Key('map-list-spot-${spot.id}'),
      onTap: onTap,
      leading: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: color.withValues(alpha: .14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(categoryIcon(spot.category), color: color),
      ),
      title: Text(
        spot.nameFor(mapLanguage(context)),
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        [
          if (spot.nameJa.isNotEmpty) spot.nameJa,
          prefecture?.name ?? spot.prefecture,
          categoryLabel(context, spot.category),
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
    );
  }
}

class _PrefectureTile extends StatelessWidget {
  const _PrefectureTile({
    required this.prefecture,
    required this.spotCount,
    required this.jobCount,
    required this.wage,
    required this.onTap,
  });

  final PrefectureShape prefecture;
  final int spotCount;
  final int? jobCount;
  final int? wage;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: Key('map-list-prefecture-${prefecture.code}'),
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        child: Text(
          prefecture.nameJa.isEmpty ? '?' : prefecture.nameJa.characters.first,
          style: AppTypography.japanese(fontSize: 16),
        ),
      ),
      title: Text(
        '${prefecture.name}  ${prefecture.nameJa}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        [
          '$spotCount ${'tempat'.localized(context)}',
          if (jobCount != null) '$jobCount ${'lowongan'.localized(context)}',
          if (wage != null && wage! > 0)
            '${'Upah minimum'.localized(context)} ¥$wage/${'jam'.localized(context)}',
        ].join(' · '),
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.query, required this.tab});

  final String query;
  final MapListTab tab;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(
        query.trim().isEmpty
            ? (tab == MapListTab.spots
                  ? 'Belum ada tempat untuk filter ini.'.localized(context)
                  : 'Data prefektur belum tersedia.'.localized(context))
            : '${'Tidak ada hasil untuk'.localized(context)} "${query.trim()}"',
        key: const Key('map-list-empty'),
        textAlign: TextAlign.center,
      ),
    ),
  );
}
