import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../connector/meshcore_connector.dart';
import '../helpers/snack_bar_builder.dart';
import '../l10n/l10n.dart';
import '../models/contact.dart';
import '../services/nodakmesh/nodakmesh_hub_service.dart';
import '../services/nodakmesh/repeater_claim_flow.dart';
import '../services/nodakmesh/repeater_cli_session.dart';
import '../services/nodakmesh/repeater_hardware.dart';
import '../services/prizm/prizm_api_client.dart';
import '../services/prizm/prizm_auth.dart';
import '../services/prizm/prizm_availability.dart';
import '../services/prizm/prizm_observer_service.dart';
import '../theme/mesh_theme.dart';
import '../utils/open_link.dart';
import 'mesh_nav_tile.dart';
import 'mesh_ui.dart';
import 'repeater_claim_sheet.dart';

/// Hardware, firmware and Prizm for one repeater or room on its hub screen.
///
/// As admin it reads `board` and `ver` once per app run, puts back a name
/// left changed by an interrupted claim, and keeps the Prizm profile's
/// hardware current when the user maintains it. "Claim on Prizm" runs the
/// mesh-proof claim, only when tapped.
class RepeaterPrizmSection extends StatelessWidget {
  final Contact repeater;
  final bool isAdmin;

  const RepeaterPrizmSection({
    super.key,
    required this.repeater,
    required this.isAdmin,
  });

  @override
  Widget build(BuildContext context) {
    // Trees without the hub (tests of other screens) show nothing.
    if (NodakMeshHubService.maybeWatch(context) == null ||
        PrizmObserverService.maybeWatch(context) == null) {
      return const SizedBox.shrink();
    }
    return _Section(repeater: repeater, isAdmin: isAdmin);
  }
}

class _Section extends StatefulWidget {
  final Contact repeater;
  final bool isAdmin;

  const _Section({required this.repeater, required this.isAdmin});

  @override
  State<_Section> createState() => _RepeaterPrizmSectionState();
}

enum _ProfileState { idle, loading, loaded, failed }

class _RepeaterPrizmSectionState extends State<_Section> {
  RepeaterCliSession? _cli;
  bool _detecting = false;
  bool _restoring = false;
  bool _sharing = false;
  PrizmRepeaterProfile? _profile;
  _ProfileState _profileState = _ProfileState.idle;
  bool? _wasSignedIn;

  String get _pk => widget.repeater.publicKeyHex.toLowerCase();

  NodakMeshHubService get _hub => context.read<NodakMeshHubService>();

  @override
  void initState() {
    super.initState();
    if (widget.isAdmin) {
      _cli = RepeaterCliSession(
        context.read<MeshCoreConnector>(),
        widget.repeater,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void dispose() {
    _cli?.dispose();
    super.dispose();
  }

  bool get _connected => context.read<MeshCoreConnector>().isConnected;

  Future<void> _start() async {
    if (_cli != null && _connected) {
      await _restoreIfPending();
      if (!mounted) return;
      await _detect();
    }
    if (!mounted) return;
    await _loadProfile(autoShare: true);
  }

  Future<void> _restoreIfPending() async {
    final pending = _hub.restoreStore.get(_pk);
    final cli = _cli;
    if (pending == null || cli == null) return;
    setState(() => _restoring = true);
    final ok = await restoreRepeaterName(
      cli: cli,
      store: _hub.restoreStore,
      restore: pending,
    );
    if (!mounted) return;
    setState(() => _restoring = false);
    showDismissibleSnackBar(
      context,
      content: Text(
        ok ? context.l10n.hub_restoredName : context.l10n.hub_restoreNeeded,
      ),
    );
  }

  Future<void> _detect({bool force = false}) async {
    final cli = _cli;
    if (cli == null || !_connected) return;
    setState(() => _detecting = true);
    await _hub.detectHardware(widget.repeater, cli, force: force);
    if (!mounted) return;
    setState(() => _detecting = false);
    final profile = _profile;
    if (profile != null && profile.canEdit) {
      await _shareIfChanged(profile);
    }
  }

  bool get _prizmShown => PrizmAvailability.visible(context, listen: false);

  Future<void> _loadProfile({required bool autoShare}) async {
    final prizm = context.read<PrizmObserverService>();
    if (!widget.isAdmin || !prizm.isSignedIn || !_prizmShown) return;
    setState(() => _profileState = _ProfileState.loading);
    try {
      final profile = await _hub.repeaterProfile(_pk);
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _profileState = _ProfileState.loaded;
      });
      if (autoShare && profile.canEdit) await _shareIfChanged(profile);
    } catch (_) {
      if (mounted) setState(() => _profileState = _ProfileState.failed);
    }
  }

  /// Sends the hardware when it differs from the profile, without asking:
  /// the user maintains the repeater, and only these two fields change.
  Future<void> _shareIfChanged(PrizmRepeaterProfile profile) async {
    final hw = _hub.hardwareStore.get(_pk);
    if (hw == null || !hardwareDiffers(hw, profile) || _sharing) return;
    await _share(quiet: true);
  }

  Future<void> _share({bool quiet = false}) async {
    final l10n = context.l10n;
    final hub = _hub;
    setState(() => _sharing = true);
    String message;
    var ok = false;
    var forbidden = false;
    try {
      await hub.shareHardware(_pk);
      _profile = _withHardware(_profile, hub.hardwareStore.get(_pk));
      message = l10n.hub_shared;
      ok = true;
    } on PrizmApiException catch (e) {
      message = e.statusCode == 403
          ? l10n.hub_shareForbidden
          : l10n.hub_shareFailed;
      forbidden = e.statusCode == 403;
    } catch (_) {
      message = l10n.hub_shareFailed;
    }
    if (!mounted) return;
    setState(() => _sharing = false);
    if (forbidden) unawaited(_loadProfile(autoShare: false));
    if (!quiet || !ok) {
      showDismissibleSnackBar(context, content: Text(message));
    }
  }

  static PrizmRepeaterProfile? _withHardware(
    PrizmRepeaterProfile? p,
    RepeaterHardware? hw,
  ) {
    if (p == null || hw == null) return p;
    return PrizmRepeaterProfile(
      hardware: hw.hardware ?? p.hardware,
      firmware: hw.firmware ?? p.firmware,
      hardwareSource: 'app',
      hardwareAt: DateTime.now(),
      canEdit: p.canEdit,
      maintainer: p.maintainer,
      maintainers: p.maintainers,
    );
  }

  Future<void> _claim() async {
    final cli = _cli;
    if (cli == null) return;
    final flow = RepeaterClaimFlow(
      pk: _pk,
      fallbackName: widget.repeater.name,
      cli: cli,
      api: _hub.claimApi,
      store: _hub.restoreStore,
      onClaimed: () async {
        final hw = _hub.hardwareStore.get(_pk);
        if (hw == null || hw.isEmpty) return true;
        await _hub.shareHardware(_pk);
        return true;
      },
    );
    await showRepeaterClaimSheet(context, flow);
    // The sheet can't close while the flow runs, so it is finished here.
    flow.dispose();
    if (!mounted) return;
    unawaited(context.read<PrizmObserverService>().refreshClaims());
    await _loadProfile(autoShare: true);
  }

  Future<void> _retryRestore() async {
    await _restoreIfPending();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Rebuild when the hardware cache or sign-in changes.
    final hub = context.watch<NodakMeshHubService>();
    final prizm = context.watch<PrizmObserverService>();
    // Signing in from here (or elsewhere) loads the profile.
    final signedIn = prizm.isSignedIn;
    if (_wasSignedIn == false && signedIn) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadProfile(autoShare: true));
      });
    }
    _wasSignedIn = signedIn;
    final connected = context.select<MeshCoreConnector, bool>(
      (c) => c.isConnected,
    );
    final prizmShown = PrizmAvailability.visible(context);
    final hw = hub.hardwareStore.get(_pk);
    final pendingRestore = widget.isAdmin ? hub.restoreStore.get(_pk) : null;

    final children = <Widget>[];
    if (widget.isAdmin) {
      children.addAll([
        SectionHeader(
          l10n.hub_hardware,
          trailing: _detecting
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
        ),
        if (pendingRestore != null)
          MeshCard(
            borderColor: scheme.tertiary,
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: scheme.tertiary),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _restoring
                        ? l10n.hub_restoringName
                        : l10n.hub_restoreNeeded,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                if (!_restoring)
                  TextButton(
                    onPressed: connected ? _retryRestore : null,
                    child: Text(l10n.hub_restoreAction),
                  ),
              ],
            ),
          ),
        MeshCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              _ValueRow(
                icon: Icons.memory,
                label: l10n.hub_hardware,
                value: hw?.hardware,
                waiting: _detecting,
              ),
              const Divider(height: 1, indent: 16),
              _ValueRow(
                icon: Icons.system_update_alt,
                label: l10n.hub_firmware,
                value: hw?.firmware,
                waiting: _detecting,
                trailing: IconButton(
                  tooltip: l10n.hub_detectAgain,
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: _detecting || !connected
                      ? null
                      : () => unawaited(_detect(force: true)),
                ),
              ),
            ],
          ),
        ),
      ]);
    }
    if (prizmShown) {
      final rows = <Widget>[
        if (widget.isAdmin) ..._adminPrizmRows(prizm, hw, connected),
        MeshNavTile(
          icon: Icons.open_in_new,
          title: l10n.hub_viewOnPrizm,
          showChevron: false,
          onTap: () => unawaited(
            openExternalLink(
              context,
              prizmNodeUrl(widget.repeater.publicKeyHex),
            ),
          ),
        ),
      ];
      children.addAll([
        SectionHeader(l10n.hub_repeaterSection),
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
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  List<Widget> _adminPrizmRows(
    PrizmObserverService prizm,
    RepeaterHardware? hw,
    bool connected,
  ) {
    final l10n = context.l10n;
    if (!prizm.isSignedIn) {
      return [
        MeshNavTile(
          icon: Icons.cloud_upload_outlined,
          title: l10n.hub_shareToPrizm,
          subtitle: l10n.hub_shareSignedOut,
          busy: prizm.signInBusy,
          onTap: () => unawaited(prizm.signIn()),
        ),
      ];
    }
    final profile = _profile;
    if (_profileState == _ProfileState.loading && profile == null) {
      return [
        MeshNavTile(
          icon: Icons.cloud_upload_outlined,
          title: l10n.hub_shareToPrizm,
          subtitle: l10n.hub_shareLoading,
          busy: true,
          onTap: null,
        ),
      ];
    }
    if (profile == null) {
      return [
        MeshNavTile(
          icon: Icons.cloud_off_outlined,
          title: l10n.hub_shareToPrizm,
          subtitle: l10n.hub_shareOffline,
          onTap: () => unawaited(_loadProfile(autoShare: true)),
        ),
      ];
    }
    if (profile.canEdit) {
      final current =
          hw != null && !hw.isEmpty && !hardwareDiffers(hw, profile);
      return [
        MeshNavTile(
          icon: current
              ? Icons.cloud_done_outlined
              : Icons.cloud_upload_outlined,
          title: l10n.hub_shareToPrizm,
          subtitle: hw == null || hw.isEmpty
              ? l10n.hub_shareNothing
              : current
              ? l10n.hub_shareShared
              : l10n.hub_shareCanEdit,
          busy: _sharing,
          onTap: hw == null || hw.isEmpty ? null : () => unawaited(_share()),
        ),
      ];
    }
    return [
      MeshNavTile(
        icon: Icons.cloud_upload_outlined,
        title: l10n.hub_shareToPrizm,
        subtitle: l10n.hub_shareNotMaintainer,
        onTap: null,
      ),
      MeshNavTile(
        icon: Icons.verified_user_outlined,
        title: l10n.hub_claimOnPrizm,
        subtitle: l10n.hub_claimOnPrizmSubtitle,
        onTap: connected && _cli != null ? () => unawaited(_claim()) : null,
      ),
    ];
  }
}

/// A read-only value row: label, the value in mono on its own line (an em
/// dash until the repeater answered).
class _ValueRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? value;
  final bool waiting;
  final Widget? trailing;

  const _ValueRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.waiting,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, trailing == null ? 16 : 4, 12),
      child: Row(
        children: [
          Icon(icon, size: 24, color: scheme.onSurfaceVariant),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: meshTileTitleStyle(theme)),
                const SizedBox(height: 2),
                Text(
                  value ?? (waiting ? l10n.hub_detecting : '—'),
                  style: value == null
                      ? theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        )
                      : MeshTheme.mono(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: scheme.onSurface,
                        ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
