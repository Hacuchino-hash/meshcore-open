import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/snack_bar_builder.dart';
import '../l10n/l10n.dart';
import '../services/nodakmesh/nodakmesh_hub_service.dart';
import '../services/nodakmesh/nodakmesh_setup.dart';
import '../services/prizm/prizm_availability.dart';
import 'mesh_nav_tile.dart';
import 'mesh_ui.dart';
import 'nodakmesh_logo_icon.dart';
import 'prizm_observer_status.dart';

/// "Set up for NodakMesh": each row reads the radio's live state, and fixes
/// it only when its button is tapped.
class NodakMeshSetupChecklist extends StatelessWidget {
  const NodakMeshSetupChecklist({super.key});

  @override
  Widget build(BuildContext context) {
    final hub = context.watch<NodakMeshHubService>();
    // The rows read radio params and channels from the connector.
    final connected = context.select<MeshCoreConnector, bool>(
      (c) => c.isConnected,
    );
    context.select<MeshCoreConnector, Object?>(
      (c) => (
        c.currentFreqHz,
        c.currentBwHz,
        c.currentSf,
        c.currentCr,
        c.channels.length,
        c.hasLoadedChannels,
        c.isSyncingChannels,
      ),
    );
    final l10n = context.l10n;
    if (!connected) {
      return MeshCard(
        padding: EdgeInsets.zero,
        child: MeshNavTile(
          icon: Icons.bluetooth_disabled,
          title: l10n.hub_setupTitle,
          subtitle: l10n.hub_setupConnect,
          showChevron: false,
        ),
      );
    }
    final status = hub.setupStatus;
    final connector = context.read<MeshCoreConnector>();
    final busy = hub.setupBusy;
    final rows = <Widget>[
      _CheckRow(
        icon: Icons.settings_input_antenna,
        title: l10n.hub_checkPresetTitle,
        state: status.preset,
        done: l10n.hub_checkPresetDone,
        todo: l10n.hub_checkPresetTodo(_radioSummary(connector)),
        action: l10n.hub_checkPresetAction,
        busy: busy,
        onFix: () => _applyPreset(context, hub),
      ),
      _CheckRow(
        icon: Icons.tag,
        title: l10n.hub_checkChannelTitle,
        state: status.channel,
        done: l10n.hub_checkChannelDone,
        todo: l10n.hub_checkChannelTodo,
        action: l10n.hub_checkChannelAction,
        busy: busy,
        onFix: () => _joinChannel(context, hub),
      ),
      _CheckRow(
        icon: Icons.campaign_outlined,
        title: l10n.hub_checkAdvertTitle,
        state: status.advert,
        done: l10n.hub_checkAdvertDone,
        todo: l10n.hub_checkAdvertTodo,
        action: l10n.hub_checkAdvertAction,
        busy: busy,
        onFix: () => _sendAdvert(context, hub),
      ),
      if (PrizmAvailability.visible(context))
        _CheckRow(
          icon: Icons.cell_tower,
          title: l10n.hub_checkObserverTitle,
          state: status.observer,
          done: l10n.hub_checkObserverDone,
          todo: l10n.hub_checkObserverTodo,
          action: l10n.hub_checkObserverAction,
          busy: false,
          onFix: () => pushPrizmObserverScreen(context),
        ),
    ];
    return MeshCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16),
            rows[i],
          ],
        ],
      ),
    );
  }

  static String _radioSummary(MeshCoreConnector c) {
    final freq = c.currentFreqHz;
    final bw = c.currentBwHz;
    if (freq == null || bw == null) return '—';
    final mhz = (freq / 1000).toStringAsFixed(3);
    final khz = (bw / 1000).toString().replaceAll(RegExp(r'\.0$'), '');
    return '$mhz MHz, $khz kHz, SF${c.currentSf ?? '?'}, CR 4/${c.currentCr ?? '?'}';
  }

  static Future<void> _applyPreset(
    BuildContext context,
    NodakMeshHubService hub,
  ) async {
    final ok = await hub.applyNodakMeshPreset();
    if (!context.mounted) return;
    showDismissibleSnackBar(
      context,
      content: Text(
        ok ? context.l10n.hub_presetApplied : context.l10n.hub_presetFailed,
      ),
    );
  }

  static Future<void> _joinChannel(
    BuildContext context,
    NodakMeshHubService hub,
  ) async {
    final result = await hub.joinNodakMeshChannel();
    if (!context.mounted) return;
    final l10n = context.l10n;
    final text = switch (result) {
      ChannelJoinResult.joined ||
      ChannelJoinResult.alreadyJoined => l10n.hub_channelJoined,
      ChannelJoinResult.waitForSync => l10n.channels_waitForSync,
      ChannelJoinResult.noFreeSlot => l10n.channels_noFreeSlots,
      ChannelJoinResult.offline => l10n.hub_setupConnect,
    };
    showDismissibleSnackBar(context, content: Text(text));
  }

  static Future<void> _sendAdvert(
    BuildContext context,
    NodakMeshHubService hub,
  ) async {
    final ok = await hub.sendFloodAdvert();
    if (!context.mounted || !ok) return;
    showDismissibleSnackBar(
      context,
      content: Text(context.l10n.hub_advertSent),
    );
  }
}

class _CheckRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final SetupState state;
  final String done;
  final String todo;
  final String action;
  final bool busy;
  final VoidCallback onFix;

  const _CheckRow({
    required this.icon,
    required this.title,
    required this.state,
    required this.done,
    required this.todo,
    required this.action,
    required this.busy,
    required this.onFix,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (stateIcon, stateColor) = switch (state) {
      SetupState.done => (Icons.check_circle, scheme.primary),
      SetupState.todo => (
        Icons.radio_button_unchecked,
        scheme.onSurfaceVariant,
      ),
      SetupState.unknown => (Icons.hourglass_empty, scheme.onSurfaceVariant),
    };
    final subtitle = switch (state) {
      SetupState.done => done,
      SetupState.todo => todo,
      SetupState.unknown => context.l10n.hub_checkWaiting,
    };
    return Semantics(
      container: true,
      checked: state == SetupState.done,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(stateIcon, size: 24, color: stateColor),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 18, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(title, style: meshTileTitleStyle(theme)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (state == SetupState.todo) ...[
              const SizedBox(width: 8),
              TextButton(onPressed: busy ? null : onFix, child: Text(action)),
            ],
          ],
        ),
      ),
    );
  }
}

/// The checklist in a sheet, from the first-connect card.
Future<void> showNodakMeshSetupSheet(BuildContext context) => showMeshSheet(
  context,
  builder: (sheetContext) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BottomSheetHeader(
            title: sheetContext.l10n.hub_setupTitle,
            subtitle: sheetContext.l10n.hub_setupDescription,
          ),
          const SizedBox(height: 8),
          const NodakMeshSetupChecklist(),
        ],
      ),
    ),
  ),
);

/// Shown on the Channels screen after connecting a radio that isn't set up
/// for NodakMesh (wrong preset or no `#nodakmesh`). Closing it hides it for
/// that radio for good. It never changes anything by itself.
class NodakMeshSetupBanner extends StatelessWidget {
  const NodakMeshSetupBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final hub = NodakMeshHubService.maybeWatch(context);
    if (hub == null) return const SizedBox.shrink();
    final show = context.select<MeshCoreConnector, bool>(
      (_) => hub.showSetupPrompt,
    );
    if (!show) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return MeshCard(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              NodakMeshLogoIcon(size: 24, color: scheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l10n.hub_setupPromptTitle,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, size: 20),
                tooltip: l10n.common_close,
                onPressed: () => unawaited(hub.dismissSetupPrompt()),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 36, right: 12),
            child: Text(
              l10n.hub_setupPromptBody,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 36),
            child: FilledButton.tonal(
              onPressed: () => unawaited(showNodakMeshSetupSheet(context)),
              child: Text(l10n.hub_setupPromptAction),
            ),
          ),
        ],
      ),
    );
  }
}
