import 'dart:io' show Platform;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Phone notifications for new print requests (flutter_local_notifications 22.x).
///
/// Every call is wrapped so a notification problem can never crash the app or
/// stop the request list from refreshing.
class RequestNotifier {
  RequestNotifier({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _ready = false;
  int _nextId = 100;

  /// Fixed id of the silent "watching" notice kept while the app runs (must not be 0).
  static const _watchId = 7;

  static const _requestsChannel = AndroidNotificationDetails(
    'new_requests',
    'New print requests',
    channelDescription: 'Alerts when a customer sends files to print',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.message,
    color: Color(0xFF087E78),
  );

  static const _watchChannel = AndroidNotificationDetails(
    'watching',
    'Watching for requests',
    channelDescription: 'Keeps PrintNow checking for new requests in the background',
    importance: Importance.low,
    priority: Priority.low,
    playSound: false,
    enableVibration: false,
    ongoing: true,
    showWhen: false,
    color: Color(0xFF087E78),
  );

  bool get _android => !kIsWeb && Platform.isAndroid;
  bool get _apple => !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  Future<void> init() async {
    if (_ready || kIsWeb) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_printnow'),
          // Permission is asked only when the owner turns notifications on.
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
      );
      _ready = true;
    } catch (_) {
      _ready = false;
    }
  }

  /// Asks the phone for permission to show notifications. Returns true if allowed.
  Future<bool> requestPermission() async {
    await init();
    if (!_ready) return false;
    try {
      if (_android) {
        final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        final granted = await android?.requestNotificationsPermission();
        return granted ?? true; // Android 12 and older: allowed by default
      }
      if (_apple) {
        final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
        final granted = await ios?.requestPermissions(alert: true, badge: true, sound: true);
        return granted ?? false;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  Future<void> _show(String title, String body) async {
    await init();
    if (!_ready) return;
    try {
      await _plugin.show(
        id: _nextId++,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: _requestsChannel,
          iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
        ),
      );
      if (_nextId > 100000) _nextId = 100;
    } catch (_) {/* never let a notification break polling */}
  }

  /// "New print request" with who sent it, e.g. "Aisyah · Block A 101 · 2 files".
  Future<void> showNewRequests({required int count, required String detail}) {
    final title = count == 1 ? 'New print request' : '$count new print requests';
    return _show(title, detail.isEmpty ? 'Open PrintNow to review and approve.' : detail);
  }

  /// Side 1 of a double-sided job finished printing while the app was in the background.
  Future<void> showFlipNeeded(String customer) =>
      _show('Time to flip the paper', 'Front pages for $customer are done. Open PrintNow to print the backs.');

  /// Android: a silent ongoing notice that keeps the app alive in the background,
  /// so it can keep checking for requests. Start it while the app is open.
  Future<void> startWatching() async {
    if (!_android) return;
    await init();
    if (!_ready) return;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await android?.startForegroundService(
        id: _watchId,
        title: 'PrintNow is watching for requests',
        body: 'You will get a notification when a customer sends files.',
        notificationDetails: _watchChannel,
        // Type comes from AndroidManifest.xml (passing it here crashes Android 10-13).
        // Not sticky: if Android stops it, it is not restarted without the app.
        startType: AndroidServiceStartType.startNotSticky,
      );
    } catch (_) {/* not allowed right now (e.g. app in background); polling still works while open */}
  }

  Future<void> stopWatching() async {
    if (!_android || !_ready) return;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await android?.stopForegroundService();
    } catch (_) {/* ignore */}
  }
}
