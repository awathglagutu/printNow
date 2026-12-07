import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import 'api/print_api.dart';
import 'models/print_job.dart';
import 'notifications.dart';
import 'utils/format.dart';

enum AppPhase { loading, setup, locked, unlocked }

enum HostStatus { unknown, online, dryRun, offline }

enum HistoryFilter { active, done, issues }

/// Single source of truth for connection, jobs, polling and settings.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState({FlutterSecureStorage? storage, LocalAuthentication? auth, RequestNotifier? notifier})
      : _storage = storage ?? FlutterSecureStorage(),
        _auth = auth ?? LocalAuthentication(),
        _notifier = notifier ?? RequestNotifier();

  final FlutterSecureStorage _storage;
  final LocalAuthentication _auth;
  final RequestNotifier _notifier;

  static const _kUrl = 'base_url';
  static const _kPin = 'print_pin';
  static const _kBiometrics = 'biometrics_enabled';
  static const _kBiometricPrompted = 'biometric_prompted';
  static const _kThreshold = 'approval_threshold';
  static const _kDryRunReminders = 'dry_run_reminders';
  static const _kPrinter = 'preferred_printer';
  static const _kNotifications = 'request_notifications';

  static const relockAfter = Duration(minutes: 5);
  static const activePoll = Duration(seconds: 3);
  static const idlePoll = Duration(seconds: 10);
  static const healthPoll = Duration(seconds: 30);
  /// How often to check for new requests while the app is in the background
  /// (only when notifications are on).
  static const backgroundPoll = Duration(seconds: 15);

  // ---- connection ----
  AppPhase phase = AppPhase.loading;
  String? baseUrl;
  String? _pin;
  PrintApi? _api;
  String? lockMessage;
  HostStatus hostStatus = HostStatus.unknown;
  HealthInfo? health;

  // ---- data ----
  List<PrintJob> jobs = const [];
  int pendingCount = 0;
  DateTime? lastUpdated;
  String? loadError;
  bool hasLoadedOnce = false;
  final Set<int> busyIds = {};
  List<String> printers = const [];
  DuplexSettings duplexSettings = const DuplexSettings();

  /// Jobs per status in the whole database (from the last refresh).
  Map<String, int> statusCounts = const {};

  int get doneCount => statusCounts['done'] ?? 0;
  int get issuesCount => (statusCounts['failed'] ?? 0) + (statusCounts['rejected'] ?? 0);

  // ---- settings ----
  bool biometricsAvailable = false;
  bool biometricsEnabled = false;
  bool biometricPrompted = false;
  int approvalThreshold = 20;
  bool dryRunReminders = true;
  String preferredPrinter = 'default';
  bool notificationsEnabled = false;

  final _newRequests = StreamController<int>.broadcast();

  /// Emits the number of newly arrived pending requests while the app is open.
  Stream<int> get newRequests => _newRequests.stream;

  final _flipNeeded = StreamController<PrintJob>.broadcast();

  /// Emits a double-sided job the moment its side 1 has finished printing.
  Stream<PrintJob> get flipNeeded => _flipNeeded.stream;
  Set<int>? _knownFlipIds;

  Timer? _pollTimer;
  Timer? _backgroundTimer;
  Timer? _healthTimer;
  bool _refreshing = false;
  bool _foreground = true;
  DateTime? _backgroundedAt;
  Set<int>? _knownPendingIds;

  bool get isDryRun => health?.dryRun ?? false;

  /// Server API level this app needs (4 = multi-file requests and pricing).
  static const requiredApiVersion = 4;

  /// An old server is still running after an update (e.g. its window was left open).
  bool get serverOutdated {
    final info = health;
    return info != null && info.ok && info.apiVersion < requiredApiVersion;
  }
  bool get hasSavedConnection => baseUrl != null && _pin != null;

  List<PrintJob> get pendingJobs =>
      jobs.where((j) => j.status == JobStatus.pendingApproval).toList()..sort((a, b) => a.id.compareTo(b.id));

  /// Waiting files grouped per customer request, oldest request first.
  List<PrintBatch> get pendingBatches {
    final groups = <String, List<PrintJob>>{};
    for (final job in pendingJobs) {
      groups.putIfAbsent(job.requestCode, () => []).add(job);
    }
    return [
      for (final entry in groups.entries)
        PrintBatch(
          code: entry.key,
          files: entry.value..sort((a, b) => a.batchIndex.compareTo(b.batchIndex)),
          charged: jobs.where((j) => j.requestCode == entry.key && j.status != JobStatus.rejected).toList(),
        ),
    ];
  }

  List<PrintJob> history(HistoryFilter filter) {
    bool include(JobStatus s) => switch (filter) {
          HistoryFilter.active => s == JobStatus.queued || s.isPrinting || s.isHold || s == JobStatus.finalCheck,
          HistoryFilter.done => s == JobStatus.done,
          HistoryFilter.issues => s == JobStatus.failed || s == JobStatus.rejected,
        };
    return jobs.where((j) => include(j.status)).toList()..sort((a, b) => b.id.compareTo(a.id));
  }

  /// Printed jobs waiting for the owner's final check.
  int get finalCheckCount => jobs.where((j) => j.status == JobStatus.finalCheck).length;

  /// The double-sided job currently between its two passes (at most one).
  PrintJob? get flipJob {
    for (final job in jobs) {
      if (job.status.isHold) return job;
    }
    return null;
  }

  /// Approved jobs held back until the current flip finishes.
  int get queuedBehindFlip => jobs.where((j) => j.status == JobStatus.queued).length;

  PrintJob? jobById(int id) {
    for (final job in jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  // ------------------------------------------------------------------ setup
  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    final values = await _readAll();
    baseUrl = values[_kUrl];
    _pin = values[_kPin];
    biometricsEnabled = values[_kBiometrics] == 'true';
    biometricPrompted = values[_kBiometricPrompted] == 'true';
    approvalThreshold = int.tryParse(values[_kThreshold] ?? '') ?? 20;
    dryRunReminders = values[_kDryRunReminders] != 'false';
    preferredPrinter = values[_kPrinter] ?? 'default';
    notificationsEnabled = values[_kNotifications] == 'true';
    biometricsAvailable = await _checkBiometrics();

    if (!hasSavedConnection) {
      _setPhase(AppPhase.setup);
    } else if (biometricsEnabled && biometricsAvailable) {
      _setPhase(AppPhase.locked);
    } else {
      await _resumeSavedSession();
    }
  }

  Future<Map<String, String?>> _readAll() async {
    final keys = [_kUrl, _kPin, _kBiometrics, _kBiometricPrompted, _kThreshold, _kDryRunReminders, _kPrinter, _kNotifications];
    final result = <String, String?>{};
    for (final key in keys) {
      try {
        result[key] = await _storage.read(key: key);
      } catch (_) {
        result[key] = null; // corrupted keystore entry: treat as unset
      }
    }
    return result;
  }

  Future<void> _write(String key, String? value) async {
    try {
      if (value == null) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
    } catch (_) {/* storage unavailable; keep in-memory value */}
  }

  /// Verifies the saved PIN. If the host is offline we still open the app so
  /// the owner can see the red status pill and paste a new tunnel URL.
  Future<void> _resumeSavedSession() async {
    _api = PrintApi(baseUrl: baseUrl!, pin: _pin);
    try {
      await _api!.verifyPin();
      _enterApp();
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        lockMessage = 'The saved PIN no longer works. Enter the current PIN.';
        _setPhase(AppPhase.locked);
      } else {
        hostStatus = HostStatus.offline;
        loadError = e.message;
        _enterApp();
      }
    }
  }

  void _enterApp() {
    lockMessage = null;
    _setPhase(AppPhase.unlocked);
    _startPolling();
  }

  void _setPhase(AppPhase next) {
    phase = next;
    notifyListeners();
    _syncWatching();
  }

  /// First-time connect, or re-entering a PIN on the lock screen.
  /// Returns an error message, or null on success.
  Future<String?> connect(String rawUrl, String pin) async {
    final url = normalizeBaseUrl(rawUrl);
    if (url == null) return 'Enter a valid server URL, e.g. https://name.trycloudflare.com';
    if (pin.trim().isEmpty) return 'Enter your Print PIN.';
    final api = PrintApi(baseUrl: url, pin: pin.trim());
    try {
      health = await api.health();
      if (!health!.ok) return 'The server answered but is not healthy.';
      await api.verifyPin();
    } on ApiException catch (e) {
      return e.isUnauthorized ? 'That PIN did not match.' : e.message;
    } catch (_) {
      return 'That URL does not look like a PrintNow server.';
    }
    baseUrl = url;
    _pin = pin.trim();
    _api = api;
    hostStatus = health!.dryRun ? HostStatus.dryRun : HostStatus.online;
    await _write(_kUrl, url);
    await _write(_kPin, _pin);
    _resetData();
    _enterApp();
    return null;
  }

  Future<bool> unlockWithBiometrics() async {
    if (!biometricsAvailable || !hasSavedConnection) return false;
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock PrintNow to review print requests',
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );
      if (!ok) return false;
    } catch (_) {
      return false;
    }
    await _resumeSavedSession();
    return true;
  }

  /// Point the app at a new tunnel URL, keeping the saved PIN.
  Future<String?> updateBaseUrl(String rawUrl) async {
    if (_pin == null) return 'No saved PIN.';
    return connect(rawUrl, _pin!);
  }

  /// Save a new PIN after it was changed in the server's .env.
  Future<String?> updatePin(String newPin) async {
    if (baseUrl == null) return 'No server configured.';
    return connect(baseUrl!, newPin);
  }

  void lock() {
    _stopPolling();
    _setPhase(AppPhase.locked);
  }

  Future<void> signOut() async {
    _stopPolling();
    await _write(_kPin, null);
    await _write(_kUrl, null);
    await _write(_kBiometrics, null);
    _pin = null;
    baseUrl = null;
    _api = null;
    biometricsEnabled = false;
    _resetData();
    _setPhase(AppPhase.setup);
  }

  void _resetData() {
    jobs = const [];
    pendingCount = 0;
    printers = const [];
    statusCounts = const {};
    hasLoadedOnce = false;
    _knownPendingIds = null;
    _knownFlipIds = null;
    loadError = null;
  }

  Future<bool> _checkBiometrics() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------ polling
  void _startPolling() {
    _stopPolling();
    checkHealth();
    refresh();
    _healthTimer = Timer.periodic(healthPoll, (_) => checkHealth());
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _healthTimer?.cancel();
    _backgroundTimer?.cancel();
    _pollTimer = null;
    _healthTimer = null;
    _backgroundTimer = null;
  }

  // ------------------------------------------------------------ notifications
  /// Keeps the silent "watching" notice (Android) in step with the setting:
  /// on while unlocked with notifications on, off otherwise.
  void _syncWatching() {
    if (notificationsEnabled && phase == AppPhase.unlocked) {
      if (_foreground) unawaited(_notifier.startWatching());
    } else {
      _backgroundTimer?.cancel();
      _backgroundTimer = null;
      unawaited(_notifier.stopWatching());
    }
  }

  /// While in the background, keep checking for new requests so they can be
  /// shown as phone notifications.
  void _startBackgroundWatch() {
    if (!notificationsEnabled || phase != AppPhase.unlocked) return;
    _backgroundTimer?.cancel();
    _backgroundTimer = Timer.periodic(backgroundPoll, (_) => refresh());
  }

  void _notifyNewRequests(Set<int> ids) {
    final groups = <String, List<PrintJob>>{};
    for (final job in jobs.where((j) => ids.contains(j.id))) {
      groups.putIfAbsent(job.requestCode, () => []).add(job);
    }
    if (groups.isEmpty) return;
    final lines = <String>[];
    for (final files in groups.values) {
      final first = files.first;
      final who = [first.customerName, first.customerRoom].where((s) => s.trim().isNotEmpty).join(' · ');
      lines.add('$who · ${files.length} ${files.length == 1 ? 'file' : 'files'}');
    }
    unawaited(_notifier.showNewRequests(count: groups.length, detail: lines.join('\n')));
  }

  void _schedule() {
    _pollTimer?.cancel();
    if (!_foreground || phase != AppPhase.unlocked) return;
    final busy = hostStatus != HostStatus.offline && jobs.any((j) => j.status.isActive);
    _pollTimer = Timer(busy ? activePoll : idlePoll, refresh);
  }

  Future<void> checkHealth() async {
    final api = _api;
    if (api == null) return;
    try {
      health = await api.health();
      hostStatus = !health!.ok
          ? HostStatus.offline
          : (health!.dryRun ? HostStatus.dryRun : HostStatus.online);
    } on ApiException {
      hostStatus = HostStatus.offline;
    }
    notifyListeners();
  }

  Future<void> refresh() async {
    final api = _api;
    if (api == null || _refreshing || phase != AppPhase.unlocked) return;
    _refreshing = true;
    try {
      final snapshot = await api.jobs(limit: 60);
      jobs = snapshot.jobs;
      pendingCount = snapshot.pendingCount;
      if (snapshot.settings != null) duplexSettings = snapshot.settings!;
      if (snapshot.counts.isNotEmpty) statusCounts = snapshot.counts;
      final flipIds = jobs.where((j) => j.status == JobStatus.awaitingFlip).map((j) => j.id).toSet();
      final knownFlips = _knownFlipIds;
      for (final job in jobs) {
        if (flipIds.contains(job.id) && (knownFlips == null || !knownFlips.contains(job.id))) {
          _flipNeeded.add(job);
          if (notificationsEnabled && !_foreground && job.customerName != 'Calibration test') {
            unawaited(_notifier.showFlipNeeded(job.customerName));
          }
        }
      }
      _knownFlipIds = flipIds;
      lastUpdated = DateTime.now();
      loadError = null;
      hasLoadedOnce = true;
      if (hostStatus == HostStatus.offline || hostStatus == HostStatus.unknown) {
        hostStatus = isDryRun ? HostStatus.dryRun : HostStatus.online;
      }
      final pendingIds = pendingJobs.map((j) => j.id).toSet();
      final known = _knownPendingIds;
      if (known != null) {
        final freshIds = pendingIds.difference(known);
        if (freshIds.isNotEmpty) {
          _newRequests.add(freshIds.length);
          if (notificationsEnabled && !_foreground) _notifyNewRequests(freshIds);
        }
      }
      _knownPendingIds = pendingIds;
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        lockMessage = 'The PIN was changed on the server. Enter the new PIN.';
        _refreshing = false;
        lock();
        return;
      }
      loadError = e.message;
      if (e.isNetwork) hostStatus = HostStatus.offline;
    } finally {
      _refreshing = false;
    }
    notifyListeners();
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      final away = _backgroundedAt;
      _backgroundedAt = null;
      if (phase != AppPhase.unlocked) return;
      if (biometricsEnabled && away != null && DateTime.now().difference(away) > relockAfter) {
        lock();
      } else {
        _startPolling();
        _syncWatching();
      }
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (_foreground) _backgroundedAt = DateTime.now();
      _foreground = false;
      _stopPolling();
      _startBackgroundWatch();
    }
  }

  // ------------------------------------------------------------------ actions
  Future<T> _withBusy<T>(int id, Future<T> Function(PrintApi api) action) async {
    final api = _api;
    if (api == null) throw const ApiException(0, 'Not connected');
    if (busyIds.contains(id)) throw const ApiException(409, 'Already working on this job');
    busyIds.add(id);
    notifyListeners();
    try {
      return await action(api);
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        lockMessage = 'The PIN was changed on the server. Enter the new PIN.';
        lock();
      }
      rethrow;
    } finally {
      busyIds.remove(id);
      notifyListeners();
      unawaited(refresh());
    }
  }

  void _replace(PrintJob updated) {
    jobs = [for (final job in jobs) job.id == updated.id ? updated : job];
    _knownPendingIds?.remove(updated.id);
    notifyListeners();
  }

  Future<PrintJob> approve(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.approve(job.id, printerName: preferredPrinter);
        _replace(updated);
        return updated;
      });

  Future<PrintJob> reject(PrintJob job, String reason) => _withBusy(job.id, (api) async {
        final updated = await api.reject(job.id, reason);
        _replace(updated);
        return updated;
      });

  /// Approve every waiting file of [batch]. Returns how many were approved.
  Future<int> approveBatch(PrintBatch batch) => _withBusyAll(
        batch.files.map((j) => j.id),
        (api) => api.approveBatch(batch.code, printerName: preferredPrinter),
      );

  Future<void> rejectBatch(PrintBatch batch, String reason) => _withBusyAll(
        batch.files.map((j) => j.id),
        (api) => api.rejectBatch(batch.code, reason),
      );

  Future<T> _withBusyAll<T>(Iterable<int> ids, Future<T> Function(PrintApi api) action) async {
    final api = _api;
    if (api == null) throw const ApiException(0, 'Not connected');
    final marked = ids.toSet();
    if (marked.any(busyIds.contains)) throw const ApiException(409, 'Already working on this request');
    busyIds.addAll(marked);
    notifyListeners();
    try {
      return await action(api);
    } on ApiException catch (e) {
      if (e.isUnauthorized) {
        lockMessage = 'The PIN was changed on the server. Enter the new PIN.';
        lock();
      }
      rethrow;
    } finally {
      busyIds.removeAll(marked);
      notifyListeners();
      unawaited(refresh());
    }
  }

  Future<PrintJob> retry(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.retry(job.id);
        _replace(updated);
        return updated;
      });

  /// Owner edits a pending request (see PrintApi.edit for keys).
  Future<PrintJob> edit(PrintJob job, Map<String, dynamic> changes) => _withBusy(job.id, (api) async {
        final updated = await api.edit(job.id, changes);
        _replace(updated);
        return updated;
      });

  Future<PrintJob> complete(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.complete(job.id);
        _replace(updated);
        return updated;
      });

  Future<PrintJob> flipReady(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.flipReady(job.id);
        _replace(updated);
        return updated;
      });

  Future<PrintJob> flipCancel(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.flipCancel(job.id);
        _replace(updated);
        return updated;
      });

  Future<PrintJob> reprintBacks(PrintJob job) => _withBusy(job.id, (api) async {
        final updated = await api.reprintBacks(job.id);
        _replace(updated);
        // Already on screen as the flip prompt; don't announce it twice.
        _knownFlipIds = {...?_knownFlipIds, updated.id};
        return updated;
      });

  Future<void> updateDuplexSettings(Map<String, dynamic> values) async {
    final api = _api;
    if (api == null) throw const ApiException(0, 'Not connected');
    duplexSettings = await api.updateSettings(values);
    notifyListeners();
  }

  Future<PrintJob> startCalibration() async {
    final api = _api;
    if (api == null) throw const ApiException(0, 'Not connected');
    final job = await api.startCalibration(printerName: preferredPrinter);
    unawaited(refresh());
    return job;
  }

  Future<void> delete(PrintJob job) => _withBusy(job.id, (api) async {
        await api.delete(job.id);
        jobs = jobs.where((j) => j.id != job.id).toList();
      });

  /// One page (10 jobs) of Done or Issues history from the server.
  Future<HistoryPage> fetchHistory(HistoryFilter filter, int page) {
    final api = _api;
    if (api == null) return Future.error(const ApiException(0, 'Not connected'));
    return api.history(filter == HistoryFilter.done ? 'done' : 'issues', page: page, pageSize: 10);
  }

  Future<Uint8List> fetchPreview(PrintJob job, {bool asPrinted = false}) {
    final api = _api;
    if (api == null) return Future.error(const ApiException(0, 'Not connected'));
    return api.preview(job.id, asPrinted: asPrinted);
  }

  Future<String?> loadPrinters() async {
    final api = _api;
    if (api == null) return 'Not connected';
    try {
      printers = await api.printers();
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  // ------------------------------------------------------------------ settings
  Future<void> setBiometricsEnabled(bool value) async {
    if (value && biometricsAvailable) {
      bool ok = false;
      try {
        ok = await _auth.authenticate(localizedReason: 'Confirm to enable quick unlock', biometricOnly: false);
      } catch (_) {
        ok = false;
      }
      if (!ok) return;
    }
    biometricsEnabled = value && biometricsAvailable;
    biometricPrompted = true;
    await _write(_kBiometrics, '$biometricsEnabled');
    await _write(_kBiometricPrompted, 'true');
    notifyListeners();
  }

  Future<void> markBiometricPrompted() async {
    biometricPrompted = true;
    await _write(_kBiometricPrompted, 'true');
  }

  Future<void> setApprovalThreshold(int value) async {
    approvalThreshold = value;
    notifyListeners();
    await _write(_kThreshold, '$value');
  }

  Future<void> setDryRunReminders(bool value) async {
    dryRunReminders = value;
    notifyListeners();
    await _write(_kDryRunReminders, '$value');
  }

  /// Turns phone notifications for new requests on or off.
  /// Returns false if the phone did not allow notifications.
  Future<bool> setNotificationsEnabled(bool value) async {
    if (value) {
      final allowed = await _notifier.requestPermission();
      if (!allowed) return false;
    }
    notificationsEnabled = value;
    notifyListeners();
    await _write(_kNotifications, '$value');
    _syncWatching();
    return true;
  }

  Future<void> setPreferredPrinter(String value) async {
    preferredPrinter = value;
    notifyListeners();
    await _write(_kPrinter, value);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    unawaited(_notifier.stopWatching());
    _newRequests.close();
    _flipNeeded.close();
    super.dispose();
  }
}
