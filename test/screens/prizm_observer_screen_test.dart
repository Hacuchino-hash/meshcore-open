import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/l10n/app_localizations_en.dart';
import 'package:meshcore_open/screens/prizm_observer_screen.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_location_source.dart';
import 'package:meshcore_open/services/prizm/prizm_observer_service.dart';
import 'package:meshcore_open/services/prizm/prizm_position.dart';
import 'package:meshcore_open/services/prizm/prizm_settings.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:meshcore_open/widgets/prizm_observer_status.dart';

final _l10n = AppLocalizationsEn();
final _pk = 'ab' * 32;

class _DeniedLocation extends PrizmLocationSource {
  @override
  Future<PrizmLocationAccess> check() async => PrizmLocationAccess.denied;
  @override
  Future<PrizmLocationAccess> request() async => PrizmLocationAccess.denied;
}

Future<PrizmObserverService> _service({
  bool sharing = true,
  bool claimedOnServer = true,
}) async {
  SharedPreferences.setMockInitialValues({'prizm_sharing': sharing});
  final prefs = await SharedPreferences.getInstance();
  final service = PrizmObserverService(
    connector: MeshCoreConnector(),
    api: PrizmApiClient(
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'user': {
              'name': 'Josh',
              'nodes': [
                if (claimedOnServer)
                  {'pk': _pk, 'name': 'Truck', 'nodeType': 'vehicle'},
              ],
            },
          }),
          200,
        ),
      ),
    ),
    location: _DeniedLocation(),
    geofence: PrizmGeofence.fromJson(
      File('assets/prizm/nd-mn.json').readAsStringSync(),
    ),
    queue: MemoryPrizmUploadQueue(),
    settings: PrizmSettings(prefs),
  );
  return service;
}

Widget _app(PrizmObserverService service, Widget home) =>
    ChangeNotifierProvider.value(
      value: service,
      child: MaterialApp(
        theme: MeshTheme.light(),
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    );

void main() {
  testWidgets('signed out: explains what is shared and offers sign-in', (
    tester,
  ) async {
    final service = await tester.runAsync(_service);
    service!.debugSetState(sessionExpired: true);
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.pumpAndSettle();

    expect(find.text(_l10n.prizm_introHeadline), findsOneWidget);
    expect(find.text(_l10n.prizm_sessionExpired), findsOneWidget);
    expect(find.text(_l10n.prizm_sharedTitle.toUpperCase()), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text(_l10n.prizm_signIn),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(_l10n.prizm_whoTrail), findsOneWidget);
    expect(find.text(_l10n.prizm_whoMap), findsOneWidget);
    expect(find.text(_l10n.prizm_controlArea), findsOneWidget);
    expect(find.widgetWithText(FilledButton, _l10n.prizm_signIn), findsOne);
  });

  testWidgets('signed in without a radio: paused, asks to connect', (
    tester,
  ) async {
    final service = await tester.runAsync(_service);
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: false, pk: _pk, name: ''),
    );
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.pumpAndSettle();

    expect(find.text(_l10n.prizm_statusPaused), findsOneWidget);
    expect(find.text('No radio connected'), findsWidgets);
    expect(find.text('Josh'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text(_l10n.prizm_connectToClaim),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(_l10n.prizm_connectToClaim), findsOneWidget);
  });

  testWidgets('an unclaimed radio offers the claim', (tester) async {
    final service = await tester.runAsync(
      () => _service(claimedOnServer: false),
    );
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: true, pk: _pk, name: 'Truck'),
      claimState: PrizmClaimState.notClaimed,
      access: PrizmLocationAccess.granted,
    );
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text("This radio isn't claimed yet"), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text(_l10n.prizm_actionClaim),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text(_l10n.prizm_actionClaim));
    await tester.pumpAndSettle();
    // The node type comes first.
    expect(find.text(_l10n.prizm_nodeTypeTitle), findsOneWidget);
    expect(find.text(_l10n.prizm_nodeType_vehicle), findsOneWidget);
  });

  testWidgets('uploading: status, counters and controls', (tester) async {
    final service = await tester.runAsync(_service);
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: true, pk: _pk, name: 'Truck'),
      claimState: PrizmClaimState.claimed,
      claimed: [PrizmClaimedNode(pk: _pk, name: 'Truck', nodeType: 'vehicle')],
      access: PrizmLocationAccess.granted,
      brokerState: PrizmBrokerState.connected,
      active: true,
      queued: 3,
      heardToday: 42,
    );
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text(_l10n.prizm_statusUploading), findsOneWidget);
    expect(find.text(_l10n.prizm_brokerConnected), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('Truck · ${_l10n.prizm_nodeClaimed}'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text(_l10n.prizm_stopClaiming),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(_l10n.prizm_nodeType_vehicle), findsOneWidget);
    await tester.ensureVisible(find.text(_l10n.prizm_stopClaiming));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_l10n.prizm_stopClaiming));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.prizm_stopClaimingTitle), findsOneWidget);
    await tester.tap(find.text(_l10n.common_cancel));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text(_l10n.prizm_deleteData),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text(_l10n.prizm_deleteData));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_l10n.prizm_deleteData));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.prizm_deleteDataTitle), findsOneWidget);
    await tester.tap(find.text(_l10n.common_cancel));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.prizm_myCoverage), findsOneWidget);
  });

  testWidgets('paused outside the area says why', (tester) async {
    final service = await tester.runAsync(_service);
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: true, pk: _pk, name: 'Truck'),
      claimState: PrizmClaimState.claimed,
      claimed: [PrizmClaimedNode(pk: _pk, name: 'Truck', nodeType: 'home')],
      access: PrizmLocationAccess.granted,
      active: true,
      gateReason: PrizmPauseReason.outsideArea,
    );
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text(_l10n.prizm_statusPaused), findsOneWidget);
    expect(find.text('Outside North Dakota and Minnesota'), findsOneWidget);
  });

  testWidgets('turning sharing on explains location before asking', (
    tester,
  ) async {
    final service = await tester.runAsync(() => _service(sharing: false));
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: false, pk: _pk, name: ''),
    );
    await tester.pumpWidget(_app(service, const PrizmObserverScreen()));
    await tester.pumpAndSettle();

    expect(find.text(_l10n.prizm_statusOff), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byType(Switch),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.prizm_locationDialogTitle), findsOneWidget);
    await tester.tap(find.text(_l10n.common_cancel));
    await tester.pumpAndSettle();
    expect(service.sharing, isFalse);
  });

  testWidgets('settings tile and app bar indicator show the status', (
    tester,
  ) async {
    final service = await tester.runAsync(_service);
    service!.debugSetState(
      session: _signedIn,
      radio: (connected: true, pk: _pk, name: 'Truck'),
      claimState: PrizmClaimState.claimed,
      claimed: [PrizmClaimedNode(pk: _pk, name: 'Truck', nodeType: 'vehicle')],
      access: PrizmLocationAccess.granted,
      active: true,
      gateReason: PrizmPauseReason.noFix,
    );
    await tester.pumpWidget(
      _app(
        service,
        Scaffold(
          appBar: AppBar(actions: const [PrizmObserverIndicator()]),
          body: const PrizmObserverSettingsTile(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(_l10n.prizm_settingsSubtitlePaused(_l10n.prizm_reasonNoFix)),
      findsOneWidget,
    );
    expect(
      find.byTooltip(
        '${_l10n.prizm_indicatorPaused}: ${_l10n.prizm_reasonNoFix}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('without the service the settings tile renders nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PrizmObserverSettingsTile())),
    );
    expect(find.byType(PrizmObserverSettingsTile), findsOneWidget);
    expect(find.byType(Card), findsNothing);
    expect(find.byType(ListTile), findsNothing);
  });
}

final _signedIn = PrizmSession(
  token: 'pza_x',
  userName: 'Josh',
  expiresAt: DateTime.utc(2100),
);
