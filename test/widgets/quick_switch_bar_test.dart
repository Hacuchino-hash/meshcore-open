import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/l10n/app_localizations.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';
import 'package:meshcore_open/widgets/quick_switch_bar.dart';

Widget _bar(double width, {double scale = 1}) => MaterialApp(
  theme: MeshTheme.light(),
  locale: const Locale('en'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: MediaQuery(
    data: MediaQueryData(
      size: Size(width, 640),
      textScaler: TextScaler.linear(scale),
    ),
    child: Scaffold(
      bottomNavigationBar: Center(
        child: SizedBox(
          width: width,
          child: QuickSwitchBar(
            selectedIndex: 3,
            onDestinationSelected: (_) {},
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('the NodakMesh tab is labelled in full when it fits', (
    tester,
  ) async {
    await tester.pumpWidget(_bar(1000));
    expect(find.text('NodakMesh'), findsOneWidget);
    expect(find.byType(NavigationDestination), findsNWidgets(4));
  });

  testWidgets('a slot too narrow for the name gets the short label', (
    tester,
  ) async {
    await tester.pumpWidget(_bar(240));
    expect(find.text('NodakMesh'), findsNothing);
    expect(find.text('Hub'), findsOneWidget);

    await tester.pumpWidget(_bar(1000, scale: 4));
    expect(find.text('Hub'), findsOneWidget);
  });
}
