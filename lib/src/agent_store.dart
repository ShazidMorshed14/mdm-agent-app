import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Device credentials returned by POST /agent/enroll.
class AgentCredentials {
  const AgentCredentials({
    required this.serverUrl,
    required this.deviceUid,
    required this.deviceSecret,
    required this.organization,
    required this.managementMode,
    this.label,
    this.assignedTo,
  });

  final String serverUrl;
  final String deviceUid;
  final String deviceSecret;
  final String organization;
  final String managementMode;
  final String? label;
  final String? assignedTo;

  Map<String, Object?> toJson() => {
    'serverUrl': serverUrl,
    'deviceUid': deviceUid,
    'deviceSecret': deviceSecret,
    'organization': organization,
    'managementMode': managementMode,
    'label': label,
    'assignedTo': assignedTo,
  };

  factory AgentCredentials.fromJson(Map<String, Object?> j) => AgentCredentials(
    serverUrl: j['serverUrl'] as String,
    deviceUid: j['deviceUid'] as String,
    deviceSecret: j['deviceSecret'] as String,
    organization: (j['organization'] as String?) ?? '',
    managementMode: (j['managementMode'] as String?) ?? 'FULLY_MANAGED',
    label: j['label'] as String?,
    assignedTo: j['assignedTo'] as String?,
  );
}

/// Result of the last sync, shown on the home screen.
class SyncStatus {
  const SyncStatus({
    this.lastSyncAt,
    this.lastError,
    this.appliedPolicyVersion,
    this.failures = const [],
    this.quarantined = false,
    this.quarantineReason,
    this.lastCommands = const [],
  });

  final DateTime? lastSyncAt;
  final String? lastError;
  final int? appliedPolicyVersion;
  final List<Map<String, String>> failures;
  final bool quarantined;
  final String? quarantineReason;
  final List<String> lastCommands;

  Map<String, Object?> toJson() => {
    'lastSyncAt': lastSyncAt?.toIso8601String(),
    'lastError': lastError,
    'appliedPolicyVersion': appliedPolicyVersion,
    'failures': failures,
    'quarantined': quarantined,
    'quarantineReason': quarantineReason,
    'lastCommands': lastCommands,
  };

  factory SyncStatus.fromJson(Map<String, Object?> j) => SyncStatus(
    lastSyncAt: j['lastSyncAt'] == null
        ? null
        : DateTime.tryParse(j['lastSyncAt'] as String),
    lastError: j['lastError'] as String?,
    appliedPolicyVersion: j['appliedPolicyVersion'] as int?,
    failures: ((j['failures'] as List?) ?? [])
        .map((e) => Map<String, String>.from(e as Map))
        .toList(),
    quarantined: (j['quarantined'] as bool?) ?? false,
    quarantineReason: j['quarantineReason'] as String?,
    lastCommands: List<String>.from((j['lastCommands'] as List?) ?? []),
  );
}

/// Kiosk as last applied from the policy (read by the home screen).
class KioskState {
  const KioskState({
    this.enabled = false,
    this.packages = const [],
    this.settingsAllowed = false,
    this.quickSettings = const [],
  });

  final bool enabled;
  final List<String> packages;

  /// Settings not blocked → Settings tile in the kiosk.
  final bool settingsAllowed;

  /// Shortcuts on the kiosk screen (WIFI, BRIGHTNESS…), independent of Settings.
  final List<String> quickSettings;

  static const off = KioskState();

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'packages': packages,
    'settingsAllowed': settingsAllowed,
    'quickSettings': quickSettings,
  };

  factory KioskState.fromJson(Map<String, Object?> j) => KioskState(
    enabled: j['enabled'] == true,
    packages: List<String>.from((j['packages'] as List?) ?? []),
    settingsAllowed: j['settingsAllowed'] == true,
    quickSettings: List<String>.from((j['quickSettings'] as List?) ?? []),
  );
}

/// Everything the agent persists. Uses SharedPreferencesAsync (no in-memory
/// cache) because the UI and the background check-in run in different isolates.
class AgentStore {
  AgentStore() : _prefs = SharedPreferencesAsync();

  final SharedPreferencesAsync _prefs;

  static const _kCreds = 'agent.credentials';
  static const _kStatus = 'agent.status';
  static const _kHidden = 'agent.hiddenByAgent';
  static const _kUninstallBlocked = 'agent.uninstallBlocked';
  static const _kConfigured = 'agent.configuredPackages';
  static const _kReportedVersion = 'agent.reportedPolicyVersion';
  static const _kInventoryHash = 'agent.inventoryHash';
  static const _kInventoryAt = 'agent.inventoryAt';
  static const _kLockUntil = 'agent.syncLockUntil';
  static const _kLastServer = 'agent.lastServerUrl';
  static const _kPushToken = 'agent.pushToken';
  static const _kWallpaper = 'agent.appliedWallpaper';
  static const _kPasswordPrompt = 'agent.lastPasswordPrompt';
  static const _kKiosk = 'agent.kiosk';

  // ─── credentials ───
  Future<AgentCredentials?> credentials() async {
    final raw = await _prefs.getString(_kCreds);
    return raw == null
        ? null
        : AgentCredentials.fromJson(jsonDecode(raw) as Map<String, Object?>);
  }

  Future<void> saveCredentials(AgentCredentials c) async {
    await _prefs.setString(_kCreds, jsonEncode(c.toJson()));
    await _prefs.setString(_kLastServer, c.serverUrl);
  }

  Future<String?> lastServerUrl() => _prefs.getString(_kLastServer);

  // ─── push (FCM) ───
  Future<String?> pushToken() => _prefs.getString(_kPushToken);
  Future<void> savePushToken(String token) =>
      _prefs.setString(_kPushToken, token);

  // ─── wallpaper ───
  Future<String?> appliedWallpaper() => _prefs.getString(_kWallpaper);
  Future<void> saveAppliedWallpaper(String key) =>
      _prefs.setString(_kWallpaper, key);

  // ─── screen-lock prompt ───
  Future<DateTime?> lastPasswordPrompt() async {
    final ms = await _prefs.getInt(_kPasswordPrompt);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> saveLastPasswordPrompt(DateTime t) =>
      _prefs.setInt(_kPasswordPrompt, t.millisecondsSinceEpoch);

  // ─── kiosk ───
  Future<KioskState> kiosk() async {
    final raw = await _prefs.getString(_kKiosk);
    return raw == null
        ? KioskState.off
        : KioskState.fromJson(jsonDecode(raw) as Map<String, Object?>);
  }

  Future<void> saveKiosk(KioskState k) =>
      _prefs.setString(_kKiosk, jsonEncode(k.toJson()));

  // ─── status ───
  Future<SyncStatus> status() async {
    final raw = await _prefs.getString(_kStatus);
    return raw == null
        ? const SyncStatus()
        : SyncStatus.fromJson(jsonDecode(raw) as Map<String, Object?>);
  }

  Future<void> saveStatus(SyncStatus s) =>
      _prefs.setString(_kStatus, jsonEncode(s.toJson()));

  // ─── what the agent changed (so it can undo exactly that) ───
  Future<Set<String>> hiddenByAgent() async =>
      (await _prefs.getStringList(_kHidden) ?? []).toSet();
  Future<void> saveHiddenByAgent(Set<String> v) =>
      _prefs.setStringList(_kHidden, v.toList()..sort());

  Future<Set<String>> uninstallBlocked() async =>
      (await _prefs.getStringList(_kUninstallBlocked) ?? []).toSet();
  Future<void> saveUninstallBlocked(Set<String> v) =>
      _prefs.setStringList(_kUninstallBlocked, v.toList()..sort());

  Future<Set<String>> configuredPackages() async =>
      (await _prefs.getStringList(_kConfigured) ?? []).toSet();
  Future<void> saveConfiguredPackages(Set<String> v) =>
      _prefs.setStringList(_kConfigured, v.toList()..sort());

  // ─── reporting bookkeeping ───
  Future<int?> reportedPolicyVersion() => _prefs.getInt(_kReportedVersion);
  Future<void> saveReportedPolicyVersion(int v) =>
      _prefs.setInt(_kReportedVersion, v);

  Future<String?> inventoryHash() => _prefs.getString(_kInventoryHash);
  Future<DateTime?> inventoryAt() async {
    final ms = await _prefs.getInt(_kInventoryAt);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> saveInventory(String hash) async {
    await _prefs.setString(_kInventoryHash, hash);
    await _prefs.setInt(_kInventoryAt, DateTime.now().millisecondsSinceEpoch);
  }

  // ─── cross-isolate sync lock (best effort) ───
  Future<bool> tryLock(Duration ttl) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final until = await _prefs.getInt(_kLockUntil) ?? 0;
    if (until > now) return false;
    await _prefs.setInt(_kLockUntil, now + ttl.inMilliseconds);
    return true;
  }

  /// Keeps the lock while a long sync (app download) is still running.
  Future<void> renewLock(Duration ttl) => _prefs.setInt(
    _kLockUntil,
    DateTime.now().millisecondsSinceEpoch + ttl.inMilliseconds,
  );

  Future<void> unlock() => _prefs.remove(_kLockUntil);

  /// Forget everything (after a release / unenroll).
  Future<void> clear() => _prefs.clear();
}
