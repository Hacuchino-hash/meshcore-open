import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../screens/prizm_observer_screen.dart';
import '../services/prizm/prizm_availability.dart';
import '../services/prizm/prizm_observer_service.dart';
import '../services/prizm/prizm_position.dart';
import 'mesh_nav_tile.dart';
import 'mesh_ui.dart';

String prizmReasonText(
  AppLocalizations l10n,
  PrizmPauseReason reason,
) => switch (reason) {
  PrizmPauseReason.notSignedIn => l10n.prizm_reasonNotSignedIn,
  PrizmPauseReason.noRadio => l10n.prizm_reasonNoRadio,
  PrizmPauseReason.notClaimed => l10n.prizm_reasonNotClaimed,
  PrizmPauseReason.locationDenied => l10n.prizm_reasonLocationDenied,
  PrizmPauseReason.locationApproximate => l10n.prizm_reasonLocationApproximate,
  PrizmPauseReason.locationServiceOff => l10n.prizm_reasonLocationServiceOff,
  PrizmPauseReason.starting => l10n.prizm_reasonStarting,
  PrizmPauseReason.sharingOff => l10n.prizm_reasonSharingOff,
  PrizmPauseReason.noFix => l10n.prizm_reasonNoFix,
  PrizmPauseReason.noFixLong => l10n.prizm_reasonNoFixLong,
  PrizmPauseReason.poorFix => l10n.prizm_reasonPoorFix,
  PrizmPauseReason.outsideArea => l10n.prizm_reasonOutsideArea,
  PrizmPauseReason.privacyZone => l10n.prizm_reasonPrivacyZone,
};

void pushPrizmObserverScreen(BuildContext context) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const PrizmObserverScreen()),
  );
}

/// Settings section for the observer, with its status as the subtitle. Renders
/// nothing when the app provides no observer service.
class PrizmObserverSettingsTile extends StatelessWidget {
  const PrizmObserverSettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    final service = PrizmObserverService.maybeWatch(context);
    if (service == null || !PrizmAvailability.visible(context, account: true)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final reasons = service.pauseReasons;
    final String subtitle;
    if (!service.isSignedIn || !service.sharing) {
      subtitle = l10n.prizm_settingsSubtitleOff;
    } else if (service.isUploading) {
      subtitle = l10n.prizm_settingsSubtitleUploading(service.sentToday);
    } else {
      subtitle = l10n.prizm_settingsSubtitlePaused(
        prizmReasonText(l10n, reasons.first),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(l10n.prizm_title),
        MeshCard(
          padding: EdgeInsets.zero,
          child: MeshNavTile(
            icon: service.isUploading
                ? Icons.cell_tower
                : Icons.cell_tower_outlined,
            iconColor: service.isUploading
                ? Theme.of(context).colorScheme.primary
                : null,
            title: l10n.prizm_title,
            subtitle: subtitle,
            onTap: () => pushPrizmObserverScreen(context),
          ),
        ),
      ],
    );
  }
}

/// Compact status for the app bar: shown while the observer is switched on
/// and a radio is connected. A filled icon while uploading, an outlined one
/// with a warning badge while paused.
class PrizmObserverIndicator extends StatelessWidget {
  const PrizmObserverIndicator({super.key});

  @override
  Widget build(BuildContext context) {
    final service = PrizmObserverService.maybeWatch(context);
    if (service == null ||
        !PrizmAvailability.visible(context) ||
        !service.isSignedIn ||
        !service.sharing ||
        !service.radioConnected) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final uploading = service.isUploading;
    final reasons = service.pauseReasons;
    final tooltip = uploading
        ? l10n.prizm_indicatorUploading
        : '${l10n.prizm_indicatorPaused}: '
              '${prizmReasonText(l10n, reasons.first)}';
    return IconButton(
      tooltip: tooltip,
      onPressed: () => pushPrizmObserverScreen(context),
      icon: Badge(
        isLabelVisible: !uploading,
        smallSize: 8,
        backgroundColor: scheme.tertiary,
        child: Icon(
          uploading ? Icons.cell_tower : Icons.cell_tower_outlined,
          size: 22,
          color: uploading ? scheme.primary : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
