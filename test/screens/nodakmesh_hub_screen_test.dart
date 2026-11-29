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
import 'package:meshcore_open/screens/nodakmesh_hub_screen.dart';
import 'package:meshcore_open/services/nodakmesh/nodakmesh_hub_service.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';
import 'package:meshcore_open/services/prizm/prizm_availability.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_location_source.dart';
import 'package:meshcore_open/services/prizm/prizm_observer_service.dart';
import 'package:meshcore_open/services/prizm/prizm_settings.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';

final _l10n = AppLocalizationsEn();
final _radioPk = 'aa' * 32;
final _towerPk = 'bb' * 32;
final _quietPk = 'cc' * 32;
const _fargo = (lat: 46.8772, lon: -96.7898);
const _denver = (lat: 39.7392, lon: -104.9903);

final _signedIn = PrizmSession(
  token: 'pza_test',
  userName: 'Josh',
  expiresAt: DateTime(2027),
);

/// Prizm with one claimed radio and two maintained repeaters: one heard an
/// hour ago, one silent for 4 days.
http.Response _prizm(http.Request request) {
  final now = DateTime.now().toUtc();
  String ago(Duration d) => now.subtract(d).toIso8601String();
  final path = request.url.path;
  if (path == '/api/prizm/me') {
    return http.Response(
      jsonEncode({
        'user': {
          'name': 'Josh',
          'nodes': [
            {'pk': _radioPk, 'name': 'Josh T-Deck', 'nodeType': 'handheld'},
          ],
          'maintains': [
            {'pk': _towerPk, 'name': 'Fargo Tower'},
            {'pk': _quietPk, 'name': 'Quiet Hill'},
          ],
        },
      }),
      200,
    );
  }
  if (path == '/api/stats') {
    return http.Response(
      jsonEncode({
        'counts': {'repeaters': 67, 'rooms': 5, 'companions': 32},
      }),
      200,
    );
  }
  if (path == '/api/observers') {
    return http.Response(
      jsonEncode({
        'observers': [
          {'last_seen': ago(const Duration(minutes: 2))},
          {'last_seen': ago(const Duration(minutes: 20))},
          {'last_seen': ago(const Duration(days: 2))},
        ],
      }),
      200,
    );
  }
  if (path == '/api/prizm/mobile-observers') {
    return http.Response(jsonEncode({'online': 1}), 200);
  }
  if (path.endsWith('/battery')) {
    return http.Response(jsonEncode({'latest_mv': 3987}), 200);
  }
  if (path.startsWith('/api/nodes/')) {
    final pk = path.split('/')[3];
    final heard = pk == _quietPk
        ? const Duration(days: 4)
        : pk == _towerPk
        ? const Duration(hours: 1)
        : const Duration(minutes: 5);
    return http.Response(
      jsonEncode({
        'node': {'name': '', 'role': 'repeater', 'last_heard': ago(heard)},
      }),
      200,
    );
  }
  return http.Response('{}', 404);
}

class _Setup {
  final PrizmObserverService prizm;
  final NodakMeshHubService hub;
  final PrizmAvailability availability;
  final MeshCoreConnector connector;

  _Setup(this.prizm, this.hub, this.availability, this.connector);
}

class _NoLocation extends PrizmLocationSource {
  @override
  Future<PrizmLocationAccess> check() async => PrizmLocationAccess.denied;
}

Future<_Setup> _setup({
  bool offline = false,
  ({double lat, double lon})? phone = _fargo,
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final shared = await SharedPreferences.getInstance();
  final connector = MeshCoreConnector();
  final prizm = PrizmObserverService(
    connector: connector,
    api: PrizmApiClient(
      client: MockClient((request) async {
        if (offline) throw const SocketException('offline');
        return _prizm(request);
      }),
    ),
    location: _NoLocation(),
    geofence: PrizmGeofence.fromJson(
      File('assets/prizm/nd-mn.json').readAsStringSync(),
    ),
    queue: MemoryPrizmUploadQueue(),
    settings: PrizmSettings(shared),
  );
  final availability = PrizmAvailability(
    prefs: shared,
    fence: PrizmGeofence.fromJson(
      File('assets/prizm/nd-mn.json').readAsStringSync(),
    ),
    phonePosition: () async => phone,
    askLocation: () async => PrizmLocationAccess.denied,
    radioPosition: () => null,
    signedIn: () => prizm.isSignedIn,
  );
  await availability.refresh();
  final hub = NodakMeshHubService(
    connector: connector,
    prizm: prizm,
    prefs: shared,
  );
  return _Setup(prizm, hub, availability, connector);
}

Widget _app(_Setup s, {bool dark = false}) => MultiProvider(
  providers: [
    ChangeNotifierProvider.value(value: s.connector),
    ChangeNotifierProvider.value(value: s.prizm),
    ChangeNotifierProvider.value(value: s.availability),
    ChangeNotifierProvider.value(value: s.hub),
  ],
  child: MaterialApp(
    theme: dark ? MeshTheme.dark() : MeshTheme.light(),
    locale: const Locale('en'),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: const NodakMeshHubScreen(),
  ),
);

Future<void> _pump(WidgetTester tester, _Setup s) async {
  await tester.pumpWidget(_app(s));
  // Let the refresh's HTTP calls finish (they are real futures).
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) => tester
    .scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);

void main() {
  testWidgets('signed out: network numbers and a sign-in prompt', (
    tester,
  ) async {
    final s = (await tester.runAsync(_setup))!;
    s.prizm.debugSetState(radio: (connected: false, pk: _radioPk, name: ''));
    await _pump(tester, s);

    expect(find.text(_l10n.hub_tagline), findsOneWidget);
    expect(find.text('67'), findsOneWidget);
    expect(
      find.text('2'),
      findsOneWidget,
      reason: 'observers in the last hour',
    );
    expect(find.text('1'), findsOneWidget, reason: 'phones observing');
    expect(find.textContaining('Updated'), findsOneWidget);
    await _scrollTo(tester, find.text(_l10n.hub_signInPrompt));
    expect(find.text(_l10n.prizm_signIn), findsOneWidget);
    await _scrollTo(tester, find.text(_l10n.hub_linkDiscord));
    expect(find.text(_l10n.hub_setupConnect), findsOneWidget);
  });

  testWidgets('signed in: your nodes with the 72-hour rule', (tester) async {
    final s = (await tester.runAsync(_setup))!;
    s.prizm.debugSetState(
      session: _signedIn,
      radio: (connected: false, pk: _radioPk, name: ''),
    );
    await _pump(tester, s);

    await _scrollTo(tester, find.text('Quiet Hill'));
    expect(find.text('Josh T-Deck'), findsOneWidget);
    expect(find.text('Fargo Tower'), findsOneWidget);
    // An hour of silence is only "last heard".
    expect(
      find.textContaining('Repeater you maintain\nLast heard 1h ago'),
      findsOneWidget,
    );
    // Four days is down, and only that row says so.
    expect(find.textContaining('Down: last heard 4d ago'), findsOneWidget);
    expect(find.text(_l10n.hub_down), findsOneWidget);
    expect(find.textContaining('3.99\u00a0V'), findsNWidgets(3));
    expect(find.text(_l10n.hub_signInPrompt), findsNothing);
  });

  testWidgets('offline: cached numbers with their age', (tester) async {
    final cached = PrizmNetworkStats(
      repeaters: 61,
      rooms: 4,
      companions: 30,
      observersNow: 3,
      fetchedAt: DateTime.now().subtract(const Duration(hours: 2)),
    );
    final s = (await tester.runAsync(
      () => _setup(
        offline: true,
        prefs: {'nodakmesh_network_stats': jsonEncode(cached.toJson())},
      ),
    ))!;
    s.prizm.debugSetState(radio: (connected: false, pk: _radioPk, name: ''));
    await _pump(tester, s);

    expect(find.text('61'), findsOneWidget);
    expect(find.text(_l10n.hub_offlineFrom('2h ago')), findsOneWidget);
    expect(find.text(_l10n.hub_networkUnavailable), findsNothing);
  });

  testWidgets('offline with nothing cached: says so and offers retry', (
    tester,
  ) async {
    final s = (await tester.runAsync(() => _setup(offline: true)))!;
    s.prizm.debugSetState(radio: (connected: false, pk: _radioPk, name: ''));
    await _pump(tester, s);

    expect(find.text(_l10n.hub_networkUnavailable), findsOneWidget);
    expect(find.text(_l10n.common_retry), findsOneWidget);
  });

  testWidgets('outside North Dakota and Minnesota: no Prizm, links stay', (
    tester,
  ) async {
    final s = (await tester.runAsync(() => _setup(phone: _denver)))!;
    s.prizm.debugSetState(radio: (connected: false, pk: _radioPk, name: ''));
    await _pump(tester, s);

    expect(find.text(_l10n.hub_network.toUpperCase()), findsNothing);
    expect(find.text(_l10n.hub_yourNodes.toUpperCase()), findsNothing);
    expect(find.text(_l10n.hub_prizmUnknownBody), findsNothing);
    await _scrollTo(tester, find.text(_l10n.hub_linkDiscord));
    expect(find.text(_l10n.hub_linkGettingStarted), findsOneWidget);
    expect(find.text(_l10n.hub_linkPrizm), findsNothing);
  });

  testWidgets('location unknown: one gentle card to check', (tester) async {
    final s = (await tester.runAsync(() => _setup(phone: null)))!;
    s.prizm.debugSetState(radio: (connected: false, pk: _radioPk, name: ''));
    await _pump(tester, s);

    expect(find.text(_l10n.hub_prizmUnknownBody), findsOneWidget);
    expect(find.text(_l10n.hub_prizmCheck), findsOneWidget);
    expect(find.text(_l10n.hub_network.toUpperCase()), findsNothing);
  });
}
