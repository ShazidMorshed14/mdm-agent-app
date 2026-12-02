import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';

import '../agent_store.dart';
import 'sync_engine.dart';

/// Firebase Cloud Messaging: the backend sends a data-only `{type: SYNC}` push
/// whenever a policy changes or a command is queued; the agent checks in at once.
///
/// The push carries nothing else — policies and commands still come from
/// POST /agent/checkin, so a missed push only means waiting for the 15-minute
/// background check-in. Phones without Google Play services simply never get a token.

/// Runs in a background isolate when a push arrives and the app isn't in front.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  if (message.data['type'] == 'SYNC') {
    await SyncEngine().run(reason: 'push', waitIfBusy: true);
  }
}

abstract final class PushSync {
  static bool _ready = false;

  /// Call once at app start. Never throws (no Google services → push stays off).
  static Future<void> initialize() async {
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
      FirebaseMessaging.onMessage.listen((message) {
        if (message.data['type'] == 'SYNC') {
          SyncEngine().run(reason: 'push', waitIfBusy: true);
        }
      });
      // Registration tokens (getToken/onTokenRefresh) are what the backend's FCM HTTP v1
      // `message.token` targets. They're deprecated in favour of register()/onRegistered
      // (installation IDs) but still supported — switch together with the backend.
      // ignore: deprecated_member_use
      FirebaseMessaging.instance.onTokenRefresh.listen((token) async {
        await AgentStore().savePushToken(token);
        SyncEngine().run(reason: 'push-token', waitIfBusy: true);
      });
      _ready = true;
      unawaited(
        refreshToken(),
      ); // can take 15 s on a new phone — never delay enrollment
    } catch (e) {
      debugPrint('Push unavailable: $e');
    }
  }

  /// Saves the current FCM token; the next check-in sends it to the backend.
  static Future<void> refreshToken() async {
    if (!_ready) return;
    try {
      // ignore: deprecated_member_use
      final token = await FirebaseMessaging.instance.getToken().timeout(
        const Duration(seconds: 15),
      );
      if (token != null) await AgentStore().savePushToken(token);
    } catch (e) {
      debugPrint('Push token unavailable: $e');
    }
  }
}
