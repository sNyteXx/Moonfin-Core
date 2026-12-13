import 'package:flutter/material.dart';
import 'package:moonfin_design/moonfin_design.dart';

import '../../../../data/models/aggregated_item.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../ui/widgets/mediabar/aya_media_bar.dart'
    show MediaBarIndicatorBars;
import '../../../../ui/widgets/mediabar/media_bar_nav_arrow.dart';
import '../../../../ui/widgets/mediabar/media_bar_title.dart';

/// Only Home's presentation widgets, never its slide feed, ratings lookups or
/// trailer player. The vault screen owns the backdrop and the current slide.
class VaultMediaBar extends StatelessWidget {
  const VaultMediaBar({
    super.key,
    required this.item,
    required this.count,
    required this.current,
    required this.focused,
    required this.onStep,
    required this.onOpen,
  });

  final AggregatedItem item;
  final int count;
  final int current;
  final bool focused;
  final ValueChanged<int> onStep;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 720;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      height: size.height * (focused ? 0.62 : 0.36),
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpen,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 76 : 16,
                vertical: 12,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  width: wide ? size.width * 0.48 : size.width - 32,
                  child: _details(context),
                ),
              ),
            ),
          ),
          if (wide && count > 1)
            ...mediaBarNavArrows(
              context,
              onPrevious: () => onStep(-1),
              onNext: () => onStep(1),
            ),
        ],
      ),
    );
  }

  Widget _details(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final metadata = [
      ?item.productionYear?.toString(),
      ?item.officialRating,
      if (item.runtime case final time?) l10n.durationMinutes(time.inMinutes),
      if (item.communityRating case final rating?)
        '★ ${rating.toStringAsFixed(1)}',
      ...item.genres.take(3),
    ].join('   ·   ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        MediaBarTitle(
          title: item.displayTitle,
          shadows: const [Shadow(blurRadius: 16)],
        ),
        if (metadata.isNotEmpty)
          Text(
            metadata,
            style: text.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        if (item.overview?.isNotEmpty ?? false)
          Text(
            item.overview!,
            style: text.bodyLarge,
            maxLines: focused ? 3 : 2,
            overflow: TextOverflow.ellipsis,
          ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            spacing: 20,
            children: [
              ExcludeFocus(
                child: FilledButton.icon(
                  onPressed: onOpen,
                  style: FilledButton.styleFrom(
                    foregroundColor: focused
                        ? AppColorScheme.onButtonFocused
                        : AppColorScheme.onButtonNormal,
                    backgroundColor: focused
                        ? AppColorScheme.buttonFocused
                        : AppColorScheme.buttonNormal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.info_outline),
                  label: Text(l10n.details),
                ),
              ),
              if (count > 1)
                MediaBarIndicatorBars(count: count, current: current),
            ],
          ),
        ),
      ],
    );
  }
}
