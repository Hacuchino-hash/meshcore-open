import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:meshcore_open/connector/meshcore_connector.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/l10n/app_localizations_en.dart';
import 'package:meshcore_open/models/channel.dart';
import 'package:meshcore_open/services/nodakmesh/nodakmesh_hub_service.dart';
import 'package:meshcore_open/services/prizm/prizm_geo.dart';
import 'package:meshcore_open/services/prizm/prizm_observer_service.dart';
import 'package:meshcore_open/services/prizm/prizm_settings.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:meshcore_open/widgets/nodakmesh_setup_checklist.dart';

final _l10n = AppLocalizationsEn();

/// A connected radio with settings the test chooses; records radio writes.
class FakeRadio extends MeshCoreConnector {
  int freq;
  int bw;
  int sf;
  int cr;
  List<Channel> radioChannels;
  final List<String> writes = [];

  FakeRadio({
    this.freq = 910525,
    this.bw = 250000,
    this.sf = 11,
    this.cr = 5,
    this.radioChannels = const [],
  });

  @override
  bool get isConnected => true;
  @override
  Uint8List? get selfPublicKey => Uint8List.fromList(List.filled(32, 0xaa));
  @override
  int? get currentFreqHz => freq;
  @override
  int? get currentBwHz => bw;
  @override
  int? get currentSf => sf;
  @override
  int? get currentCr => cr;
  @override
  List<Channel> get channels => radioChannels;
  @override
  bool get hasLoadedChannels => true;
  @override
  bool get isSyncingChannels => false;
  @override
  int get maxChannels => 8;

  @override
  Future<bool> setRadioParams(
    int freqHz,
    int bwHz,
    int sf,
    int cr, {
    bool? clientRepeat,
  }) async {
    writes.add('radio $freqHz $bwHz $sf $cr');
    freq = freqHz;
    bw = bwHz;
    this.sf = sf;
    this.cr = cr;
    notifyListeners();
    return true;
  }

  @override
  Future<void> refreshDeviceInfo() async {}

  @override
  Future<void> setChannel(int index, String name, Uint8List psk) async {
    writes.add('channel $index $name');
    radioChannels = [
      ...radioChannels,
      Channel(index: index, name: name, psk: psk),
    ];
    notifyListeners();
  }

  @override
  Future<void> sendSelfAdvert({bool flood = true}) async {
    writes.add('advert flood=$flood');
  }
}

Future<(FakeRadio, NodakMeshHubService, PrizmObserverService)> _setup(
  FakeRadio radio,
) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final prizm = PrizmObserverService(
    connector: radio,
    geofence: PrizmGeofence.fromJson(
      File('assets/prizm/nd-mn.json').readAsStringSync(),
    ),
    queue: MemoryPrizmUploadQueue(),
    settings: PrizmSettings(prefs),
  );
  final hub = NodakMeshHubService(connector: radio, prizm: prizm, prefs: prefs);
  return (radio, hub, prizm);
}

Widget _app(
  FakeRadio radio,
  NodakMeshHubService hub,
  PrizmObserverService prizm,
  Widget child,
) => MultiProvider(
  providers: [
    ChangeNotifierProvider<MeshCoreConnector>.value(value: radio),
    ChangeNotifierProvider.value(value: prizm),
    ChangeNotifierProvider.value(value: hub),
  ],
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
    home: Scaffold(body: ListView(children: [child])),
  ),
);

void main() {
  testWidgets('a radio off the preset and channel: card and fixes, '
      'nothing changes until tapped', (tester) async {
    final (radio, hub, prizm) = (await tester.runAsync(
      () => _setup(FakeRadio()),
    ))!;
    await tester.pumpWidget(
      _app(
        radio,
        hub,
        prizm,
        const Column(
          children: [NodakMeshSetupBanner(), NodakMeshSetupChecklist()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(_l10n.hub_setupPromptTitle), findsOneWidget);
    expect(
      find.text(
        _l10n.hub_checkPresetTodo('910.525 MHz, 250 kHz, SF11, CR 4/5'),
      ),
      findsOneWidget,
    );
    expect(find.text(_l10n.hub_checkChannelTodo), findsOneWidget);
    expect(find.text(_l10n.hub_checkAdvertTodo), findsOneWidget);
    expect(radio.writes, isEmpty);

    await tester.tap(find.text(_l10n.hub_checkPresetAction));
    await tester.pumpAndSettle();
    expect(radio.writes, ['radio 910525 62500 7 5']);
    expect(find.text(_l10n.hub_checkPresetDone), findsOneWidget);

    await tester.tap(find.text(_l10n.hub_checkChannelAction));
    await tester.pumpAndSettle();
    expect(radio.writes.last, 'channel 0 #nodakmesh');
    expect(find.text(_l10n.hub_checkChannelDone), findsOneWidget);

    // Set up now: the first-connect card goes away by itself.
    expect(find.text(_l10n.hub_setupPromptTitle), findsNothing);

    await tester.tap(find.text(_l10n.hub_checkAdvertAction));
    await tester.pumpAndSettle();
    expect(radio.writes.last, 'advert flood=true');
    expect(find.text(_l10n.hub_checkAdvertDone), findsOneWidget);
  });

  testWidgets('a set-up radio shows no card and every item done', (
    tester,
  ) async {
    final psk = Channel.derivePskFromHashtag('#nodakmesh');
    final (radio, hub, prizm) = (await tester.runAsync(
      () => _setup(
        FakeRadio(
          bw: 62500,
          sf: 7,
          radioChannels: [Channel(index: 2, name: '#nodakmesh', psk: psk)],
        ),
      ),
    ))!;
    await tester.pumpWidget(
      _app(
        radio,
        hub,
        prizm,
        const Column(
          children: [NodakMeshSetupBanner(), NodakMeshSetupChecklist()],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_l10n.hub_setupPromptTitle), findsNothing);
    expect(find.text(_l10n.hub_checkPresetDone), findsOneWidget);
    expect(find.text(_l10n.hub_checkChannelDone), findsOneWidget);
    expect(find.text(_l10n.hub_checkPresetAction), findsNothing);
  });

  testWidgets('closing the card hides it for that radio', (tester) async {
    final (radio, hub, prizm) = (await tester.runAsync(
      () => _setup(FakeRadio()),
    ))!;
    await tester.pumpWidget(
      _app(radio, hub, prizm, const NodakMeshSetupBanner()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(_l10n.common_close));
    await tester.pumpAndSettle();
    expect(find.text(_l10n.hub_setupPromptTitle), findsNothing);
    expect(hub.setupPromptDismissed('aa' * 32), isTrue);
    expect(radio.writes, isEmpty);
  });
}
