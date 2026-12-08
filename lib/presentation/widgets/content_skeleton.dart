import 'package:flutter/material.dart';

class SkeletonBlock extends StatelessWidget {
  const SkeletonBlock({super.key, this.width, required this.height});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(5),
    ),
  );
}

class ResultsSkeleton extends StatelessWidget {
  const ResultsSkeleton({super.key, required this.label, this.parking = false});

  final String label;
  final bool parking;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    label: label,
    child: ExcludeSemantics(
      child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 6,
        itemBuilder: (_, index) => ListTile(
          minTileHeight: parking ? 84 : 72,
          leading: SkeletonBlock(
            width: parking ? 36 : 24,
            height: parking ? 36 : 24,
          ),
          title: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FractionallySizedBox(
              widthFactor: index.isEven ? .68 : .53,
              child: const SkeletonBlock(height: 14),
            ),
          ),
          subtitle: const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: .43,
                child: SkeletonBlock(height: 10),
              ),
            ),
          ),
          trailing: parking ? const SkeletonBlock(width: 40, height: 36) : null,
        ),
      ),
    ),
  );
}

class RouteSummarySkeleton extends StatelessWidget {
  const RouteSummarySkeleton({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    label: label,
    child: const Padding(
      padding: EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SkeletonBlock(width: 96, height: 23),
          SizedBox(height: 8),
          SkeletonBlock(width: 66, height: 13),
          SizedBox(height: 16),
          SkeletonBlock(width: double.infinity, height: 45),
        ],
      ),
    ),
  );
}
