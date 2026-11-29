import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../services/prizm/prizm_geo.dart';
import '../services/prizm/prizm_observer_service.dart';
import '../theme/mesh_theme.dart';
import '../widgets/adaptive_app_bar_title.dart';
import '../widgets/empty_state.dart';
import '../widgets/mesh_nav_tile.dart';
import '../widgets/mesh_ui.dart';
import 'location_picker_screen.dart';

/// Circles where nothing is uploaded.
class PrizmPrivacyZonesScreen extends StatelessWidget {
  const PrizmPrivacyZonesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: AdaptiveAppBarTitle(l10n.prizm_zonesTitle),
        centerTitle: true,
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => unawaited(_add(context)),
        icon: const Icon(Icons.add_location_alt_outlined),
        label: Text(l10n.prizm_zoneAdd),
        tooltip: l10n.prizm_zoneAdd,
      ),
      body: SafeArea(
        top: false,
        child: Consumer<PrizmObserverService>(
          builder: (context, service, _) {
            final zones = service.zones;
            return ListView(
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 88),
              children: [
                MeshInfoCard(l10n.prizm_zonesExplain),
                if (zones.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 32),
                    child: EmptyState(
                      icon: Icons.shield_outlined,
                      title: l10n.prizm_zonesEmpty,
                      subtitle: l10n.prizm_zonesEmptyHint,
                    ),
                  )
                else ...[
                  const SizedBox(height: 8),
                  MeshCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var i = 0; i < zones.length; i++) ...[
                          if (i > 0) const Divider(height: 1, indent: 16),
                          _ZoneRow(
                            zone: zones[i],
                            onDelete: () => unawaited(
                              service.setZones([...zones]..removeAt(i)),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _add(BuildContext context) async {
    final l10n = context.l10n;
    final service = context.read<PrizmObserverService>();
    final fix = service.latestFix;
    final source = await showMeshSheet<String>(
      context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          BottomSheetHeader(title: l10n.prizm_zoneAdd),
          MeshNavTile(
            icon: Icons.my_location,
            title: l10n.prizm_zoneAddHere,
            subtitle: fix == null ? l10n.prizm_zoneNoFix : null,
            onTap: fix == null
                ? null
                : () => Navigator.pop(sheetContext, 'here'),
          ),
          MeshNavTile(
            icon: Icons.map_outlined,
            title: l10n.prizm_zoneAddMap,
            onTap: () => Navigator.pop(sheetContext, 'map'),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
    if (source == null || !context.mounted) return;
    LatLng? point;
    if (source == 'here' && fix != null) {
      point = LatLng(fix.lat, fix.lon);
    } else {
      point = await Navigator.push<LatLng>(
        context,
        MaterialPageRoute(
          builder: (_) => LocationPickerScreen(
            initial: fix == null ? null : LatLng(fix.lat, fix.lon),
          ),
        ),
      );
    }
    if (point == null || !context.mounted) return;
    final zone = await showDialog<PrizmPrivacyZone>(
      context: context,
      builder: (_) => _ZoneDialog(point: point!),
    );
    if (zone == null) return;
    await service.setZones([...service.zones, zone]);
  }
}

class _ZoneRow extends StatelessWidget {
  final PrizmPrivacyZone zone;
  final VoidCallback onDelete;

  const _ZoneRow({required this.zone, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: Row(
        children: [
          Icon(Icons.shield_outlined, size: 24, color: scheme.onSurfaceVariant),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  zone.name.isEmpty ? l10n.prizm_zoneUnnamed : zone.name,
                  style: meshTileTitleStyle(theme),
                ),
                const SizedBox(height: 2),
                Text(
                  '${l10n.prizm_zoneRadiusValue(zone.radiusMeters.round())} · '
                  '${zone.lat.toStringAsFixed(4)}, '
                  '${zone.lon.toStringAsFixed(4)}',
                  style: MeshTheme.mono(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.prizm_zoneDelete,
            icon: Icon(Icons.delete_outline, color: scheme.error),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

class _ZoneDialog extends StatefulWidget {
  final LatLng point;

  const _ZoneDialog({required this.point});

  @override
  State<_ZoneDialog> createState() => _ZoneDialogState();
}

class _ZoneDialogState extends State<_ZoneDialog> {
  final TextEditingController _name = TextEditingController();
  double _radius = PrizmPrivacyZone.defaultRadiusMeters;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.prizm_zoneAdd),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 32,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: l10n.prizm_zoneName,
                hintText: l10n.prizm_zoneNameHint,
              ),
            ),
            const SizedBox(height: 8),
            Text(l10n.prizm_zoneRadius),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in PrizmPrivacyZone.radiusChoices)
                  ChoiceChip(
                    label: Text(l10n.prizm_zoneRadiusValue(r.round())),
                    selected: _radius == r,
                    onSelected: (_) => setState(() => _radius = r),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            PrizmPrivacyZone(
              name: _name.text.trim(),
              lat: widget.point.latitude,
              lon: widget.point.longitude,
              radiusMeters: _radius,
            ),
          ),
          child: Text(l10n.prizm_zoneSave),
        ),
      ],
    );
  }
}

/// The public channels whose traffic is uploaded whole, each with a switch.
class PrizmSharedChannelsScreen extends StatelessWidget {
  const PrizmSharedChannelsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: AdaptiveAppBarTitle(l10n.prizm_channelsTitle),
        centerTitle: true,
      ),
      body: SafeArea(
        top: false,
        child: Consumer<PrizmObserverService>(
          builder: (context, service, _) {
            final excluded = service.excludedChannels;
            final channels = service.publicChannels;
            return MeshSettingsTileTheme(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
                children: [
                  MeshInfoCard(l10n.prizm_channelsExplain),
                  const SizedBox(height: 8),
                  MeshCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var i = 0; i < channels.length; i++) ...[
                          if (i > 0) const Divider(height: 1, indent: 16),
                          SwitchListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            secondary: Icon(
                              channels[i].isPublicChannel
                                  ? Icons.public
                                  : Icons.tag,
                              size: 24,
                            ),
                            title: Text(channels[i].name),
                            value: !excluded.contains(channels[i].pskHex),
                            onChanged: (on) => unawaited(
                              service.setChannelShared(channels[i], on),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
