import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../config.dart';
import 'sync_engine.dart';

const _periodicName = 'manush-shield-checkin';
const _oneOffName = 'manush-shield-checkin-now';

/// Entry point of the background isolate (WorkManager). Must be top-level.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    final outcome = await SyncEngine().run(reason: 'background');
    // `false` asks WorkManager to retry with backoff (network down etc.).
    return outcome != SyncOutcome.failed;
  });
}

abstract final class BackgroundSync {
  static Future<void> initialize() =>
      Workmanager().initialize(callbackDispatcher);

  /// Survives reboots and app restarts. Re-registering keeps the existing schedule.
  static Future<void> schedule() => Workmanager().registerPeriodicTask(
    _periodicName,
    'checkin',
    frequency: AgentConfig.backgroundInterval,
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    constraints: Constraints(networkType: NetworkType.connected),
    backoffPolicy: BackoffPolicy.exponential,
    backoffPolicyDelay: const Duration(minutes: 1),
  );

  /// One run as soon as the network allows (e.g. right after enrollment).
  static Future<void> runSoon() => Workmanager().registerOneOffTask(
    _oneOffName,
    'checkin',
    existingWorkPolicy: ExistingWorkPolicy.replace,
    constraints: Constraints(networkType: NetworkType.connected),
  );

  static Future<void> cancel() => Workmanager().cancelAll();
}
