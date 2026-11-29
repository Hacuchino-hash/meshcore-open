import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../helpers/snack_bar_builder.dart';
import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../services/prizm/prizm_auth.dart';
import '../services/prizm/prizm_location_source.dart';
import '../services/prizm/prizm_observer_service.dart';
import '../services/prizm/prizm_position.dart';
import '../services/prizm/prizm_settings.dart';
import '../theme/mesh_theme.dart';
import '../widgets/adaptive_app_bar_title.dart';
import '../widgets/confirm_clear_dialog.dart';
import '../widgets/mesh_nav_tile.dart';
import '../widgets/mesh_ui.dart';
import '../widgets/network_map_online_layer.dart' show networkMapTimeAgo;
import '../widgets/prizm_observer_status.dart';
import 'prizm_privacy_screens.dart';

/// Prizm mobile observer: sign-in and what is shared before, status and
/// controls after.
class PrizmObserverScreen extends StatefulWidget {
  const PrizmObserverScreen({super.key});

  @override
  State<PrizmObserverScreen> createState() => _PrizmObserverScreenState();
}

class _PrizmObserverScreenState extends State<PrizmObserverScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final service = context.read<PrizmObserverService>();
      if (service.isSignedIn) unawaited(service.refreshClaims());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final service = context.read<PrizmObserverService>();
    // Back from the browser without signing in, or from system settings.
    if (service.signInBusy) {
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted) service.cancelSignIn();
      });
    }
    unawaited(service.recheckLocation());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: AdaptiveAppBarTitle(l10n.prizm_title),
        centerTitle: true,
      ),
      body: SafeArea(
        top: false,
        child: Consumer<PrizmObserverService>(
          builder: (context, service, _) => MeshSettingsTileTheme(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
              children: service.isSignedIn
                  ? _signedIn(context, service)
                  : _intro(context, service),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _intro(BuildContext context, PrizmObserverService service) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return [
      if (service.sessionExpired)
        _Banner(icon: Icons.lock_clock, text: l10n.prizm_sessionExpired),
      MeshCard(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(MeshRadii.sm),
              ),
              child: Icon(
                Icons.cell_tower,
                size: 28,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.prizm_introHeadline,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.prizm_introBody,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
      SectionHeader(l10n.prizm_sharedTitle),
      _PointsCard(
        points: [
          (Icons.podcasts, l10n.prizm_sharedPackets),
          (Icons.lock_outline, l10n.prizm_sharedPrivate),
          (Icons.monitor_heart_outlined, l10n.prizm_sharedHealth),
        ],
      ),
      SectionHeader(l10n.prizm_whoTitle),
      _PointsCard(
        points: [
          (Icons.person_outline, l10n.prizm_whoTrail),
          (Icons.hexagon_outlined, l10n.prizm_whoMap),
        ],
      ),
      SectionHeader(l10n.prizm_controlTitle),
      _PointsCard(
        points: [
          (Icons.map_outlined, l10n.prizm_controlArea),
          (Icons.shield_outlined, l10n.prizm_controlZones),
          (Icons.pause_circle_outline, l10n.prizm_controlPause),
        ],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (service.signInBusy) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(l10n.prizm_signInWaiting)),
                ],
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: service.cancelSignIn,
                child: Text(l10n.prizm_signInCancel),
              ),
            ] else
              FilledButton.icon(
                onPressed: () => unawaited(service.signIn()),
                icon: const Icon(Icons.login),
                label: Text(l10n.prizm_signIn),
              ),
            if (service.signInError != null) ...[
              const SizedBox(height: 12),
              Text(
                service.signInError == 'browser'
                    ? l10n.prizm_signInBrowserFailed
                    : l10n.prizm_signInFailed,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.error,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              l10n.prizm_signInNote,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _signedIn(BuildContext context, PrizmObserverService service) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return [
      _StatusCard(service: service),
      SectionHeader(l10n.prizm_sectionSharing),
      MeshCard(
        padding: EdgeInsets.zero,
        child: SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          secondary: const Icon(Icons.my_location, size: 24),
          title: Text(l10n.prizm_shareLocation),
          subtitle: Text(
            service.sharing
                ? l10n.prizm_shareLocationOn
                : l10n.prizm_shareLocationOff,
          ),
          value: service.sharing,
          onChanged: (on) => unawaited(_setSharing(context, service, on)),
        ),
      ),
      SectionHeader(l10n.prizm_sectionNode),
      _NodeCard(service: service),
      SectionHeader(l10n.prizm_sectionPrivacy),
      MeshCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            MeshNavTile(
              icon: Icons.shield_outlined,
              title: l10n.prizm_privacyZones,
              subtitle: l10n.prizm_privacyZonesSubtitle(service.zones.length),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const PrizmPrivacyZonesScreen(),
                ),
              ),
            ),
            const Divider(height: 1, indent: 16),
            MeshNavTile(
              icon: Icons.forum_outlined,
              title: l10n.prizm_channels,
              subtitle: l10n.prizm_channelsSubtitle,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const PrizmSharedChannelsScreen(),
                ),
              ),
            ),
          ],
        ),
      ),
      SectionHeader(l10n.prizm_sectionData),
      MeshCard(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            MeshNavTile(
              icon: Icons.route_outlined,
              title: l10n.prizm_myCoverage,
              subtitle: l10n.prizm_myCoverageSubtitle,
              trailing: const Icon(Icons.open_in_new, size: 22),
              showChevron: false,
              onTap: () => unawaited(
                launchUrl(
                  Uri.parse(prizmMyCoverageUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ),
            const Divider(height: 1, indent: 16),
            MeshNavTile(
              icon: Icons.hexagon_outlined,
              title: l10n.prizm_coverageMap,
              trailing: const Icon(Icons.open_in_new, size: 22),
              showChevron: false,
              onTap: () => unawaited(
                launchUrl(
                  Uri.parse(prizmCoverageMapUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ),
            const Divider(height: 1, indent: 16),
            MeshNavTile(
              icon: Icons.delete_outline,
              title: l10n.prizm_deleteData,
              subtitle: l10n.prizm_deleteDataSubtitle,
              titleColor: scheme.error,
              iconColor: scheme.error,
              showChevron: false,
              onTap: () => unawaited(_deleteData(context, service)),
            ),
          ],
        ),
      ),
      SectionHeader(l10n.prizm_sectionAccount),
      MeshCard(
        padding: EdgeInsets.zero,
        child: MeshNavTile(
          icon: Icons.logout,
          title: l10n.prizm_signOut,
          subtitle: l10n.prizm_signOutSubtitle,
          showChevron: false,
          onTap: () => unawaited(service.signOut()),
        ),
      ),
    ];
  }

  Future<void> _setSharing(
    BuildContext context,
    PrizmObserverService service,
    bool on,
  ) async {
    if (!on) {
      await service.setSharing(false);
      return;
    }
    if (service.locationAccess != PrizmLocationAccess.granted) {
      final go = await showPrizmLocationDialog(context);
      if (!go) return;
    }
    await service.setSharing(true);
  }

  Future<void> _deleteData(
    BuildContext context,
    PrizmObserverService service,
  ) async {
    final l10n = context.l10n;
    final confirmed = await showConfirmClearDialog(
      context,
      title: l10n.prizm_deleteDataTitle,
      message: l10n.prizm_deleteDataBody,
      confirmLabel: l10n.prizm_deleteDataConfirm,
    );
    if (!confirmed) return;
    final nodes = await service.deleteMyData();
    if (!context.mounted) return;
    showDismissibleSnackBar(
      context,
      content: Text(
        nodes == null ? l10n.prizm_deleteDataFailed : l10n.prizm_deleteDataDone,
      ),
    );
  }
}

/// Explains why location is needed before Android asks. True to continue.
Future<bool> showPrizmLocationDialog(BuildContext context) async {
  final l10n = context.l10n;
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.my_location),
      title: Text(l10n.prizm_locationDialogTitle),
      content: Text(l10n.prizm_locationDialogBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.prizm_locationDialogContinue),
        ),
      ],
    ),
  );
  return result == true;
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final String text;

  const _Banner({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MeshCard(
      color: scheme.errorContainer,
      borderColor: scheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 24, color: scheme.onErrorContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _PointsCard extends StatelessWidget {
  final List<(IconData, String)> points;

  const _PointsCard({required this.points});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MeshCard(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(
        children: [
          for (final (icon, text) in points)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 24, color: scheme.primary),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Uploading or paused (and why), the connection facts, and today's counts.
class _StatusCard extends StatelessWidget {
  final PrizmObserverService service;

  const _StatusCard({required this.service});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final reasons = service.pauseReasons;
    final uploading = service.isUploading;
    final off = !service.sharing;
    final (label, color, icon) = uploading
        ? (l10n.prizm_statusUploading, scheme.primary, Icons.cloud_upload)
        : off
        ? (l10n.prizm_statusOff, scheme.outline, Icons.pause_circle)
        : (l10n.prizm_statusPaused, scheme.tertiary, Icons.pause_circle);
    return MeshCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 28, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (service.isActive)
                StatusChip(
                  label: _brokerText(l10n, service.brokerState),
                  color: service.brokerState == PrizmBrokerState.connected
                      ? scheme.primary
                      : scheme.tertiary,
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (uploading)
            Text(
              l10n.prizm_statusUploadingDetail,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            for (final reason in reasons)
              _ReasonRow(service: service, reason: reason),
          const SizedBox(height: 12),
          _StatGrid(service: service),
          const SizedBox(height: 12),
          const Divider(height: 1),
          _Fact(
            icon: Icons.person_outline,
            label: l10n.prizm_signedInAs,
            value: service.userName ?? '',
          ),
          _Fact(
            icon: Icons.router_outlined,
            label: l10n.prizm_node,
            value: _nodeText(l10n, service),
          ),
          _Fact(
            icon: Icons.gps_fixed,
            label: l10n.prizm_gps,
            value: _gpsText(context, service),
          ),
          _Fact(
            icon: Icons.history,
            label: l10n.prizm_lastUpload,
            value: service.lastUploadAt == null
                ? l10n.prizm_never
                : networkMapTimeAgo(context, service.lastUploadAt!),
          ),
        ],
      ),
    );
  }

  static String _brokerText(AppLocalizations l10n, PrizmBrokerState state) =>
      switch (state) {
        PrizmBrokerState.connected => l10n.prizm_brokerConnected,
        PrizmBrokerState.connecting => l10n.prizm_brokerConnecting,
        PrizmBrokerState.offline => l10n.prizm_brokerOffline,
        PrizmBrokerState.refused => l10n.prizm_brokerRefused,
      };

  static String _nodeText(AppLocalizations l10n, PrizmObserverService s) {
    if (!s.radioConnected) return l10n.prizm_noRadio;
    final status = switch (s.claimState) {
      PrizmClaimState.claimed => l10n.prizm_nodeClaimed,
      PrizmClaimState.notClaimed => l10n.prizm_nodeNotClaimed,
      _ => l10n.prizm_nodeChecking,
    };
    final name = s.nodeName;
    return name == null || name.isEmpty ? status : '$name · $status';
  }

  static String _gpsText(BuildContext context, PrizmObserverService s) {
    final l10n = context.l10n;
    if (!s.isActive) return l10n.prizm_gpsOff;
    final fix = s.latestFix;
    if (fix == null) return l10n.prizm_gpsWaiting;
    return l10n.prizm_gpsFix(
      fix.accuracyMeters.round(),
      networkMapTimeAgo(context, fix.time),
    );
  }
}

class _StatGrid extends StatelessWidget {
  final PrizmObserverService service;

  const _StatGrid({required this.service});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tiles = [
      StatTile(
        icon: Icons.cloud_done_outlined,
        label: l10n.prizm_statSent,
        value: '${service.sentToday}',
      ),
      StatTile(
        icon: Icons.inventory_2_outlined,
        label: l10n.prizm_statQueued,
        value: '${service.queuedRecords}',
      ),
      StatTile(
        icon: Icons.podcasts,
        label: l10n.prizm_statHeard,
        value: '${service.heardToday}',
      ),
      StatTile(
        icon: Icons.cell_tower,
        label: l10n.prizm_statDirect,
        value: '${service.directNodesToday}',
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 520 ? 4 : 2;
        final width = (constraints.maxWidth - 8 * (columns - 1)) / columns;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tile in tiles) SizedBox(width: width, child: tile),
          ],
        );
      },
    );
  }
}

class _Fact extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _Fact({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(
              spacing: 8,
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  value,
                  style: MeshTheme.mono(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One reason uploads are paused, with the action that fixes it when there
/// is one.
class _ReasonRow extends StatelessWidget {
  final PrizmObserverService service;
  final PrizmPauseReason reason;

  const _ReasonRow({required this.service, required this.reason});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = prizmReasonText(l10n, reason);
    final action = switch (reason) {
      PrizmPauseReason.locationDenied ||
      PrizmPauseReason.locationApproximate ||
      PrizmPauseReason.locationServiceOff => TextButton(
        onPressed: () => unawaited(_fixLocation(context)),
        child: Text(
          service.locationAccess == PrizmLocationAccess.denied
              ? l10n.prizm_actionAllowLocation
              : l10n.prizm_actionOpenSettings,
        ),
      ),
      PrizmPauseReason.sharingOff => TextButton(
        onPressed: () => unawaited(_turnOn(context)),
        child: Text(l10n.prizm_shareLocation),
      ),
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 20, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '${text[0].toUpperCase()}${text.substring(1)}',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          ?action,
        ],
      ),
    );
  }

  Future<void> _fixLocation(BuildContext context) async {
    if (service.locationAccess == PrizmLocationAccess.denied) {
      final go = await showPrizmLocationDialog(context);
      if (go) await service.setSharing(true);
    } else {
      await service.openLocationSettings();
    }
  }

  Future<void> _turnOn(BuildContext context) async {
    if (service.locationAccess != PrizmLocationAccess.granted) {
      final go = await showPrizmLocationDialog(context);
      if (!go) return;
    }
    await service.setSharing(true);
  }
}

String prizmNodeTypeLabel(AppLocalizations l10n, String type) => switch (type) {
  'vehicle' => l10n.prizm_nodeType_vehicle,
  'home' => l10n.prizm_nodeType_home,
  'portable' => l10n.prizm_nodeType_portable,
  _ => l10n.prizm_nodeType_handheld,
};

String _nodeTypeHint(AppLocalizations l10n, String type) => switch (type) {
  'vehicle' => l10n.prizm_nodeType_vehicleHint,
  'home' => l10n.prizm_nodeType_homeHint,
  'portable' => l10n.prizm_nodeType_portableHint,
  _ => l10n.prizm_nodeType_handheldHint,
};

IconData _nodeTypeIcon(String type) => switch (type) {
  'vehicle' => Icons.directions_car_outlined,
  'home' => Icons.home_outlined,
  'portable' => Icons.backpack_outlined,
  _ => Icons.smartphone_outlined,
};

/// Lets the user pick a node type; null when dismissed.
Future<String?> showPrizmNodeTypeSheet(BuildContext context, String current) {
  final l10n = context.l10n;
  return showMeshSheet<String>(
    context,
    builder: (sheetContext) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        BottomSheetHeader(title: l10n.prizm_nodeTypeTitle),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              for (final type in prizmNodeTypes)
                MeshSheetOption(
                  label: prizmNodeTypeLabel(l10n, type),
                  subtitle: _nodeTypeHint(l10n, type),
                  selected: type == current,
                  onTap: () => Navigator.pop(sheetContext, type),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _NodeCard extends StatelessWidget {
  final PrizmObserverService service;

  const _NodeCard({required this.service});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (!service.radioConnected) {
      return MeshInfoCard(l10n.prizm_connectToClaim);
    }
    if (service.claimState != PrizmClaimState.claimed) {
      final checking = service.claimState == PrizmClaimState.checking;
      return MeshCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.prizm_claimExplain,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            if (service.claimBusy)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                  const SizedBox(width: 12),
                  Flexible(child: Text(l10n.prizm_claiming)),
                ],
              )
            else
              FilledButton.icon(
                onPressed: checking ? null : () => unawaited(_claim(context)),
                icon: const Icon(Icons.verified_user_outlined),
                label: Text(l10n.prizm_actionClaim),
              ),
          ],
        ),
      );
    }
    return MeshCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          MeshNavTile(
            icon: _nodeTypeIcon(service.nodeType),
            title: l10n.prizm_nodeType,
            subtitle: prizmNodeTypeLabel(l10n, service.nodeType),
            onTap: () => unawaited(_changeType(context)),
          ),
          const Divider(height: 1, indent: 16),
          MeshNavTile(
            icon: Icons.link_off,
            title: l10n.prizm_stopClaiming,
            subtitle: l10n.prizm_stopClaimingSubtitle,
            titleColor: scheme.error,
            iconColor: scheme.error,
            showChevron: false,
            onTap: () => unawaited(_stopClaiming(context)),
          ),
        ],
      ),
    );
  }

  Future<void> _claim(BuildContext context) async {
    final l10n = context.l10n;
    final type = await showPrizmNodeTypeSheet(context, service.nodeType);
    if (type == null) return;
    var outcome = await service.claim(type);
    if (!context.mounted) return;
    if (outcome == PrizmClaimOutcome.ownedByOther) {
      final owner = service.pendingOwner;
      final takeOver = await showConfirmClearDialog(
        context,
        title: l10n.prizm_takeOverTitle,
        message: l10n.prizm_takeOverBody(
          owner == null || owner.isEmpty ? l10n.prizm_takeOverSomeone : owner,
        ),
        confirmLabel: l10n.prizm_takeOver,
        warning: true,
      );
      if (!takeOver) {
        service.cancelTakeOver();
        return;
      }
      outcome = await service.confirmTakeOver();
      if (!context.mounted) return;
    }
    final message = switch (outcome) {
      PrizmClaimOutcome.claimed => l10n.prizm_claimDone,
      PrizmClaimOutcome.expired => l10n.prizm_claimExpired,
      PrizmClaimOutcome.signingFailed => l10n.prizm_claimSigningFailed,
      PrizmClaimOutcome.rejected when service.claimMessage != null =>
        l10n.prizm_claimRejected(service.claimMessage!),
      _ => l10n.prizm_claimFailed,
    };
    showDismissibleSnackBar(context, content: Text(message));
  }

  Future<void> _changeType(BuildContext context) async {
    final l10n = context.l10n;
    final type = await showPrizmNodeTypeSheet(context, service.nodeType);
    if (type == null || type == service.nodeType) return;
    final saved = await service.setNodeType(type);
    if (!saved && context.mounted) {
      showDismissibleSnackBar(
        context,
        content: Text(l10n.prizm_nodeTypeSaveFailed),
      );
    }
  }

  Future<void> _stopClaiming(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showConfirmClearDialog(
      context,
      title: l10n.prizm_stopClaimingTitle,
      message: l10n.prizm_stopClaimingBody,
      confirmLabel: l10n.prizm_stopClaimingConfirm,
    );
    if (!confirmed) return;
    final ok = await service.stopClaiming();
    if (!ok && context.mounted) {
      showDismissibleSnackBar(
        context,
        content: Text(l10n.prizm_stopClaimingFailed),
      );
    }
  }
}
