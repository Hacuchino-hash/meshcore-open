import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/snack_bar_builder.dart';
import '../l10n/app_localizations.dart';
import '../l10n/l10n.dart';
import '../services/nodakmesh/nodakmesh_hub_service.dart';
import '../services/nodakmesh/prizm_heard.dart';
import '../services/prizm/prizm_api_client.dart';
import '../services/prizm/prizm_auth.dart';
import '../services/prizm/prizm_availability.dart';
import '../services/prizm/prizm_observer_service.dart';
import '../theme/mesh_theme.dart';
import '../utils/main_navigation.dart';
import '../utils/open_link.dart';
import '../utils/route_transitions.dart';
import '../widgets/app_bar.dart';
import '../widgets/connect_sheet.dart';
import '../widgets/mesh_nav_tile.dart';
import '../widgets/mesh_ui.dart';
import '../widgets/nodakmesh_logo_icon.dart';
import '../widgets/nodakmesh_setup_checklist.dart';
import '../widgets/quick_switch_bar.dart';

const String _site = 'https://nodakmesh.org';

/// The NodakMesh tab: the network at a glance, the user's nodes on Prizm,
/// the set-up checklist for the connected radio, and community links.
class NodakMeshHubScreen extends StatefulWidget {
  const NodakMeshHubScreen({super.key});

  @override
  State<NodakMeshHubScreen> createState() => _NodakMeshHubScreenState();
}

class _NodakMeshHubScreenState extends State<NodakMeshHubScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refresh(force: false));
    });
  }

  Future<void> _refresh({required bool force}) async {
    final availability = context.read<PrizmAvailability?>();
    await availability?.refresh(force: force);
    if (!mounted) return;
    final prizmShown = availability?.showPrizm ?? true;
    if (prizmShown) {
      await context.read<NodakMeshHubService>().refresh(force: force);
    }
  }

  void _handleQuickSwitch(int index) {
    if (index == 3) return;
    Navigator.pushReplacement(
      context,
      buildQuickSwitchRoute(quickSwitchPage(index)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hub = context.watch<NodakMeshHubService>();
    final prizm = context.watch<PrizmObserverService>();
    final availability = PrizmAvailability.maybeWatch(context);
    final showPrizm = availability?.showPrizm ?? true;
    final connector = context.watch<MeshCoreConnector>();
    return PopScope(
      canPop: !connector.isConnected,
      child: Scaffold(
        appBar: AppBar(
          title: AppBarTitle(l10n.hub_title),
          centerTitle: true,
          automaticallyImplyLeading: false,
          actions: [
            PopupMenuButton(
              tooltip: l10n.contacts_moreOptions,
              itemBuilder: (menuContext) => [
                ...mainOverflowTrailingItems(
                  context,
                  menuContext,
                  hasPrecedingItems: false,
                ),
              ],
              icon: const Icon(Icons.more_vert),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: () => _refresh(force: true),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const _IntroCard(),
              if (showPrizm) ...[
                SectionHeader(l10n.hub_network, trailing: _StatsAge(hub: hub)),
                _NetworkCard(hub: hub),
                SectionHeader(l10n.hub_yourNodes),
                _YourNodesCard(hub: hub, prizm: prizm),
              ] else if (availability != null && availability.unknown) ...[
                SectionHeader(l10n.hub_linkPrizm),
                _PrizmUnknownCard(availability: availability),
              ],
              SectionHeader(
                l10n.hub_setupTitle,
                description: l10n.hub_setupDescription,
              ),
              const NodakMeshSetupChecklist(),
              SectionHeader(l10n.hub_links),
              _LinksCard(showPrizm: showPrizm),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: QuickSwitchBar(
            selectedIndex: 3,
            onDestinationSelected: _handleQuickSwitch,
            contactsUnreadCount: connector.getTotalContactsUnreadCount(),
            channelsUnreadCount: connector.getTotalChannelsUnreadCount(),
          ),
        ),
      ),
    );
  }
}

class _IntroCard extends StatelessWidget {
  const _IntroCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MeshCard(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(MeshRadii.sm),
            ),
            alignment: Alignment.center,
            child: NodakMeshLogoIcon(
              size: 28,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.hub_title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  context.l10n.hub_tagline,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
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

class _StatsAge extends StatelessWidget {
  final NodakMeshHubService hub;

  const _StatsAge({required this.hub});

  @override
  Widget build(BuildContext context) {
    final stats = hub.networkStats;
    final scheme = Theme.of(context).colorScheme;
    if (hub.networkLoading) {
      return const SizedBox.square(
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (stats == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final age = hub.now().difference(stats.fetchedAt);
    final ago = prizmAgo(l10n, stats.fetchedAt, hub.now());
    return Text(
      hub.networkFailed
          ? l10n.hub_offlineFrom(ago)
          : age.inMinutes < 1
          ? l10n.hub_updatedJustNow
          : l10n.hub_updatedAgo(ago),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: hub.networkFailed ? scheme.tertiary : scheme.onSurfaceVariant,
      ),
    );
  }
}

class _NetworkCard extends StatelessWidget {
  final NodakMeshHubService hub;

  const _NetworkCard({required this.hub});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stats = hub.networkStats;
    if (stats == null) {
      if (hub.networkLoading) {
        return const MeshCard(
          child: SizedBox(
            height: 72,
            child: Center(child: CircularProgressIndicator()),
          ),
        );
      }
      return ErrorRetryCard(
        message: l10n.hub_networkUnavailable,
        retryLabel: l10n.common_retry,
        onRetry: () => unawaited(hub.refreshNetwork(force: true)),
      );
    }
    final metrics = [
      (Icons.cell_tower, l10n.hub_statRepeaters, stats.repeaters),
      (Icons.sensors, l10n.hub_statObservers, stats.observersNow),
      if (stats.phonesNow != null)
        (Icons.smartphone, l10n.hub_statPhones, stats.phonesNow!),
    ];
    return Column(
      children: [
        // One card, one column per number; labels wrap between words.
        MeshCard(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < metrics.length; i++) ...[
                  if (i > 0) const VerticalDivider(width: 1),
                  Expanded(
                    child: _Metric(
                      icon: metrics[i].$1,
                      label: metrics[i].$2,
                      value: metrics[i].$3,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        MeshCard(
          padding: EdgeInsets.zero,
          child: MeshNavTile(
            icon: Icons.map_outlined,
            title: l10n.hub_openMap,
            subtitle: l10n.hub_openMapSubtitle,
            trailing: const Icon(Icons.open_in_new, size: 20),
            onTap: () => unawaited(openExternalLink(context, prizmBaseUrl)),
          ),
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  final IconData icon;
  final String label;
  final int value;

  const _Metric({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: scheme.primary),
            const SizedBox(height: 6),
            Text(
              '$value',
              style: MeshTheme.mono(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _YourNodesCard extends StatelessWidget {
  final NodakMeshHubService hub;
  final PrizmObserverService prizm;

  const _YourNodesCard({required this.hub, required this.prizm});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (!prizm.isSignedIn) {
      return MeshCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.hub_signInPrompt,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: prizm.signInBusy
                  ? null
                  : () => unawaited(prizm.signIn()),
              icon: const Icon(Icons.login),
              label: Text(l10n.prizm_signIn),
            ),
          ],
        ),
      );
    }
    final rows = <Widget>[
      for (final node in prizm.claimedNodes)
        _NodeRow(
          pk: node.pk,
          name: node.name,
          kind: l10n.hub_nodeRadio,
          icon: Icons.smartphone,
          hub: hub,
          canBeDown: false,
        ),
      for (final node in prizm.maintainedNodes)
        _NodeRow(
          pk: node.pk,
          name: node.name,
          kind: l10n.hub_nodeRepeater,
          icon: Icons.cell_tower,
          hub: hub,
          canBeDown: true,
        ),
    ];
    if (rows.isEmpty) {
      return MeshCard(
        padding: const EdgeInsets.all(16),
        child: hub.nodesLoading
            ? const Center(child: CircularProgressIndicator())
            : Text(
                l10n.hub_noNodes,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MeshCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 16),
                rows[i],
              ],
            ],
          ),
        ),
        if (hub.nodesFailed)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              l10n.hub_nodesStale,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

class _NodeRow extends StatelessWidget {
  final String pk;
  final String name;
  final String kind;
  final IconData icon;
  final NodakMeshHubService hub;

  /// Only repeaters and rooms are ever called down, and only after 72 h.
  final bool canBeDown;

  const _NodeRow({
    required this.pk,
    required this.name,
    required this.kind,
    required this.icon,
    required this.hub,
    required this.canBeDown,
  });

  static String _subtitle(
    AppLocalizations l10n,
    PrizmNodeStatus? status,
    DateTime now,
    bool canBeDown,
  ) {
    final heard = status?.lastHeard;
    final heardText = heard == null
        ? l10n.hub_notHeardYet
        : canBeDown
        ? prizmHeardLabel(l10n, heard, now)
        : l10n.hub_lastHeard(prizmAgo(l10n, heard, now));
    final mv = status?.batteryMv;
    if (mv == null || mv <= 0) return heardText;
    return '$heardText · ${l10n.hub_batteryVolts((mv / 1000).toStringAsFixed(2))}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = hub.nodeStatus(pk);
    final now = hub.now();
    final down = canBeDown && prizmCallsDown(status?.lastHeard, now);
    final scheme = Theme.of(context).colorScheme;
    final title = name.isNotEmpty
        ? name
        : (status?.name.isNotEmpty ?? false)
        ? status!.name
        : pk.substring(0, 12).toUpperCase();
    return MeshNavTile(
      icon: icon,
      title: title,
      subtitle: '$kind\n${_subtitle(l10n, status, now, canBeDown)}',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (down) ...[
            StatusChip(label: l10n.hub_down, color: scheme.error),
            const SizedBox(width: 8),
          ],
          const Icon(Icons.open_in_new, size: 20),
        ],
      ),
      onTap: () => unawaited(openExternalLink(context, prizmNodeUrl(pk))),
    );
  }
}

class _PrizmUnknownCard extends StatelessWidget {
  final PrizmAvailability availability;

  const _PrizmUnknownCard({required this.availability});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return MeshCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.map_outlined, color: theme.colorScheme.primary),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  l10n.hub_prizmUnknownBody,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.only(left: 40),
            child: OutlinedButton.icon(
              onPressed: availability.checking
                  ? null
                  : () => unawaited(_check(context)),
              icon: availability.checking
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location),
              label: Text(l10n.hub_prizmCheck),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _check(BuildContext context) async {
    await availability.checkWithPermission();
    if (!context.mounted) return;
    if (availability.unknown) {
      showDismissibleSnackBar(
        context,
        content: Text(context.l10n.hub_prizmCheckNoLocation),
      );
    } else if (availability.showPrizm) {
      unawaited(context.read<NodakMeshHubService>().refresh());
    }
  }
}

class _LinksCard extends StatelessWidget {
  final bool showPrizm;

  const _LinksCard({required this.showPrizm});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final links = [
      (
        Icons.rocket_launch_outlined,
        l10n.hub_linkGettingStarted,
        l10n.hub_linkGettingStartedSubtitle,
        '$_site/meshcore/getting-started',
      ),
      (
        Icons.devices_other,
        l10n.hub_linkDevices,
        l10n.hub_linkDevicesSubtitle,
        '$_site/meshcore/devices',
      ),
      (
        Icons.system_update_alt,
        l10n.hub_linkFirmware,
        l10n.hub_linkFirmwareSubtitle,
        '$_site/meshcore/releases',
      ),
      (
        Icons.event_outlined,
        l10n.hub_linkEvents,
        l10n.hub_linkEventsSubtitle,
        '$_site/events',
      ),
      (
        Icons.forum_outlined,
        l10n.hub_linkDiscord,
        l10n.hub_linkDiscordSubtitle,
        '$_site/discord',
      ),
      if (showPrizm)
        (
          Icons.insights_outlined,
          l10n.hub_linkPrizm,
          l10n.hub_linkPrizmSubtitle,
          prizmBaseUrl,
        ),
    ];
    return MeshCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < links.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16),
            MeshNavTile(
              icon: links[i].$1,
              title: links[i].$2,
              subtitle: links[i].$3,
              trailing: const Icon(Icons.open_in_new, size: 20),
              onTap: () => unawaited(openExternalLink(context, links[i].$4)),
            ),
          ],
        ],
      ),
    );
  }
}
