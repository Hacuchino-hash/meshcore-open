import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../l10n/app_localizations.dart';
import '../l10n/locale_tag.dart';
import '../utils/platform_info.dart';

class BackgroundService {
  /// Options for the service that keeps the radio link alive in the
  /// background.
  ///
  /// The radio link lives in the app process; once the user swipes the app
  /// away it is gone, so a lingering "connected" notification (or an
  /// automatic restart) would only be misleading. Swiping away stops the
  /// service through `android:stopWithTask="true"` in AndroidManifest.xml.
  ///
  /// `stopWithTask` must stay unset here: in flutter_foreground_task (9.2 to
  /// 11.0 at least) the option does not watch the task but stops the service
  /// as soon as no activity is resumed, which is every time the app goes to
  /// the background or the screen turns off. Android then caches and freezes
  /// the process, the Bluetooth link drops and the low-memory killer ends it.
  @visibleForTesting
  static final ForegroundTaskOptions taskOptions = ForegroundTaskOptions(
    eventAction: ForegroundTaskEventAction.repeat(5000),
    autoRunOnBoot: false,
    allowWifiLock: false,
    allowAutoRestart: false,
  );

  bool _initialized = false;
  String? Function()? _languageOverrideProvider;
  bool Function()? _wantsLocation;
  List<ForegroundServiceTypes>? _runningTypes;

  /// Whether the service should also declare the `location` type (the Prizm
  /// observer reads GPS with the screen off). Android 14+ refuses that type
  /// without a location permission, so it is only added when granted.
  void setLocationProvider(bool Function()? wantsLocation) {
    _wantsLocation = wantsLocation;
  }

  List<ForegroundServiceTypes> get _serviceTypes => [
    ForegroundServiceTypes.connectedDevice,
    if (_wantsLocation?.call() ?? false) ForegroundServiceTypes.location,
  ];

  /// Allows the app to expose its current language override (e.g. from
  /// AppSettingsService) so the foreground notification matches the app UI
  /// language instead of only the system locale.
  void setLanguageOverrideProvider(String? Function()? provider) {
    _languageOverrideProvider = provider;
  }

  Future<void> initialize() async {
    if (!PlatformInfo.isAndroid || _initialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'meshcore_background',
        channelName: 'MeshCore Background',
        channelDescription: 'Keeps MeshCore running in the background.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: taskOptions,
    );
    _initialized = true;
  }

  Future<void> start() async {
    if (!PlatformInfo.isAndroid) return;
    if (!_initialized) {
      await initialize();
    }
    final running = await FlutterForegroundTask.isRunningService;
    if (running) return;
    final l10n = await _loadLocalizations();
    Future<ServiceRequestResult> startWith(List<ForegroundServiceTypes> t) {
      _runningTypes = t;
      return FlutterForegroundTask.startService(
        serviceTypes: t,
        notificationTitle: l10n.background_serviceTitle,
        notificationText: l10n.background_serviceText,
        notificationIcon: const NotificationIcon(
          metaDataName: 'org.meshcore.open.NOTIFICATION_ICON',
        ),
        callback: startCallback,
      );
    }

    final types = _serviceTypes;
    final result = await startWith(types);
    // Android can refuse the location type (permission revoked meanwhile);
    // the radio link must keep its service regardless.
    if (result is ServiceRequestFailure && types.length > 1) {
      await startWith(const [ForegroundServiceTypes.connectedDevice]);
    }
  }

  Future<AppLocalizations> _loadLocalizations() async {
    final supported = AppLocalizations.supportedLocales;
    final override = _languageOverrideProvider?.call();
    if (override != null && override.isNotEmpty) {
      final overrideLocale = localeFromTag(override);
      final isSupported = supported.any(
        (l) => l.languageCode == overrideLocale.languageCode,
      );
      if (isSupported) {
        return AppLocalizations.delegate.load(overrideLocale);
      }
    }
    final preferred = WidgetsBinding.instance.platformDispatcher.locales;
    final match = basicLocaleListResolution(preferred, supported);
    return AppLocalizations.delegate.load(match);
  }

  /// Restarts a running service when its types should change. Call only
  /// while the app is in the foreground: Android does not let a background
  /// app start a location service.
  Future<void> refreshServiceTypes() async {
    if (!PlatformInfo.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) return;
    if (listEquals(_runningTypes, _serviceTypes)) return;
    await FlutterForegroundTask.stopService();
    await start();
  }

  static Future<void> openBatteryOptimizationSettings() async {
    if (!PlatformInfo.isAndroid) return;
    await FlutterForegroundTask.openIgnoreBatteryOptimizationSettings();
  }

  Future<void> stop() async {
    if (!PlatformInfo.isAndroid) return;
    final running = await FlutterForegroundTask.isRunningService;
    if (!running) return;
    await FlutterForegroundTask.stopService();
  }
}

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(_MeshCoreTaskHandler());
}

class _MeshCoreTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onNotificationButtonPressed(String id) {}

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }
}
