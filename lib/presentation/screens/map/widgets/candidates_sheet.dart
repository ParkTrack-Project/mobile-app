import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../domain/models/route_result.dart';
import '../../../../domain/models/zone.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/localization/app_localizations.dart';
import '../../../../core/utils/nav_math.dart';
import '../../../../core/utils/navigation_deeplink.dart';
import '../../../providers/zones_provider.dart';

class CandidatesSheet extends ConsumerWidget {
  const CandidatesSheet({
    super.key,
    required this.candidates,
    required this.onSelectByList,
    required this.onSelectOnMap,
    required this.onGo,
  });

  final List<RouteCandidate> candidates;
  final void Function(int zoneId) onSelectByList;
  final VoidCallback onSelectOnMap;
  final void Function(RouteCandidate candidate) onGo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final zones = ref.watch(filteredZonesProvider);
    
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      builder: (_, controller) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.parkingNearby,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: onSelectOnMap,
                        icon: const Icon(Icons.map_outlined, size: 18),
                        label: Text(s.map),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    s.rankingPrinciple,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView.separated(
                controller: controller,
                itemCount: candidates.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final candidate = candidates[index];
                  final zone = zones.where((z) => z.zoneId == candidate.zoneId).firstOrNull;
                  return _CandidateTile(
                    candidate: candidate,
                    zone: zone,
                    onTap: () => onSelectByList(candidate.zoneId),
                    onGo: () => onGo(candidate),
                    s: s,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CandidateTile extends StatelessWidget {
  final RouteCandidate candidate;
  final Zone? zone;
  final VoidCallback onTap;
  final VoidCallback onGo;
  final AppStrings s;

  const _CandidateTile({
    required this.candidate,
    required this.zone,
    required this.onTap,
    required this.onGo,
    required this.s,
  });

  @override
  Widget build(BuildContext context) {
    final timeStr = candidate.durationFromOriginSeconds != null
        ? formatNavDuration(candidate.durationFromOriginSeconds!, s)
        : null;
    
    // Choose color for time badge based on duration (just an example logic)
    final timeColor = _getTimeColor(candidate.durationFromOriginSeconds);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          children: [
            if (timeStr != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: timeColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  timeStr,
                  style: TextStyle(
                    color: timeColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _getAddress(),
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (candidate.distanceToDestinationMeters != null) ...[
                        Text(
                          formatNavDistance(candidate.distanceToDestinationMeters!, s),
                          style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12),
                        ),
                        const SizedBox(width: 8),
                        Icon(Icons.circle, size: 3, color: Theme.of(context).hintColor),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        '${candidate.freeCount} ${s.capacity.toLowerCase()}',
                        style: TextStyle(
                          color: candidate.freeCount > 0 ? Colors.green : Colors.red,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(Icons.circle, size: 3, color: Theme.of(context).hintColor),
                      const SizedBox(width: 8),
                      Text(
                        candidate.pay == 0 ? s.freeStatus : '${candidate.pay} ₽/${s.hourSign}',
                        style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: () => _showActionMenu(context),
              icon: const Icon(Icons.more_vert),
            ),
          ],
        ),
      ),
    );
  }

  String _getAddress() {
    if (zone?.locationType != null) {
      return switch (zone!.locationType!) {
        LocationType.street => '${s.street} #${candidate.zoneId}',
        LocationType.yard => '${s.yard} #${candidate.zoneId}',
        LocationType.openLot => '${s.openLot} #${candidate.zoneId}',
        LocationType.underground => '${s.underground} #${candidate.zoneId}',
        LocationType.multilevel => '${s.multilevel} #${candidate.zoneId}',
      };
    }
    return '${s.parkingZone} #${candidate.zoneId}';
  }

  Color _getTimeColor(int? seconds) {
    if (seconds == null) return Colors.grey;
    if (seconds < 300) return Colors.green;
    if (seconds < 600) return Colors.orange;
    return Colors.red;
  }

  void _showActionMenu(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.navigation),
              title: Text(s.goAction),
              onTap: () {
                Navigator.pop(ctx);
                onGo();
              },
            ),
            ListTile(
              leading: const Icon(Icons.map),
              title: Text(s.openInYandexMaps),
              onTap: () {
                Navigator.pop(ctx);
                final lat = zone?.geometry.firstOrNull?.latitude;
                final lon = zone?.geometry.firstOrNull?.longitude;
                if (lat != null && lon != null) {
                  openYandexNavigator(lat, lon);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}
