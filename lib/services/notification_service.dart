import 'dart:io';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';

class NotificationService {
  static FirebaseMessaging? get _fcm {
    if (kIsWeb || Platform.isWindows || Platform.isLinux) return null;
    try {
      return FirebaseMessaging.instance;
    } catch (e) {
      debugPrint('FirebaseMessaging not available: $e');
      return null;
    }
  }

  static bool _initialized = false;
  static StreamSubscription<RemoteMessage>? _onMessageSub;
  static StreamSubscription<RemoteMessage>? _onOpenedSub;
  static StreamSubscription<String>? _onTokenRefreshSub;

  static final StreamController<RemoteMessage> _onTapController =
      StreamController<RemoteMessage>.broadcast();
  static Stream<RemoteMessage> get onTap => _onTapController.stream;

  static Future<void> initialize() async {
    if (_initialized) return;

    final fcm = _fcm;
    if (fcm == null) {
      debugPrint('FCM not supported or Firebase not initialized, skipping initialization');
      return;
    }

    _initialized = true;

    // Request permissions for iOS
    NotificationSettings settings = await fcm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    if (settings.authorizationStatus == AuthorizationStatus.authorized) {
      debugPrint('User granted notification permission');
    }

    // Handle background messages
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    // Listen to foreground messages
    _onMessageSub?.cancel();
    _onMessageSub = FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      debugPrint('Got a message whilst in the foreground!');
      debugPrint('Message data: ${message.data}');

      if (message.notification != null) {
        debugPrint(
          'Message also contained a notification: ${message.notification}',
        );
      }
    });

    // Handle notification taps when app is in background
    _onOpenedSub?.cancel();
    _onOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      debugPrint('Notification tapped! (Background)');
      _onTapController.add(message);
    });

    // Handle initial message when app is opened from terminated state
    fcm.getInitialMessage().then((RemoteMessage? message) {
      if (message != null) {
        debugPrint('App opened from terminated state via notification');
        _onTapController.add(message);
      }
    });

    // Handle token refresh
    _onTokenRefreshSub?.cancel();
    _onTokenRefreshSub = fcm.onTokenRefresh.listen((newToken) {
      _updateToken(newToken);
    });

    // Get initial token
    String? token = await fcm.getToken();
    if (token != null) {
      await _updateToken(token);
    }
  }

  /// Clears server FCM token & resets listeners on sign-out so the next user
  /// on this device does not inherit notifications or stale token registration.
  static Future<void> clearOnSignOut() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      try {
        await Supabase.instance.client
            .from('profiles')
            .update({'fcm_token': null})
            .eq('id', user.id)
            .timeout(const Duration(seconds: 3));
      } catch (e) {
        debugPrint('Error clearing FCM token on signOut: $e');
      }
    }
    try {
      await _onMessageSub?.cancel();
      await _onOpenedSub?.cancel();
      await _onTokenRefreshSub?.cancel();
    } catch (_) {}
    _onMessageSub = null;
    _onOpenedSub = null;
    _onTokenRefreshSub = null;
    _initialized = false;
  }

  static Future<void> _updateToken(String token) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      try {
        await Supabase.instance.client
            .from('profiles')
            .update({'fcm_token': token})
            .eq('id', user.id);
        debugPrint('FCM Token updated successfully');
      } catch (e) {
        debugPrint('Error updating FCM token: $e');
      }
    }
  }

  static Future<void> _firebaseMessagingBackgroundHandler(
    RemoteMessage message,
  ) async {
    debugPrint("Handling a background message: ${message.messageId}");
  }

  /// Sends a push notification to a specific user via the 'send_notification' RPC.
  /// This is called by the driver app when an order is accepted.
  static Future<void> sendOrderAcceptedNotification({
    required String customerId,
    required String orderId,
    required DateTime deliveryDate,
  }) async {
    try {
      await Supabase.instance.client.rpc(
        'send_notification',
        params: {
          'user_id': customerId,
          'title': 'Commande acceptée',
          'body':
              'Livraison prévue le ${deliveryDate.day.toString().padLeft(2, '0')}/${deliveryDate.month.toString().padLeft(2, '0')}',
          'data': {'order_id': orderId},
        },
      );
    } catch (e) {
      debugPrint('Notification failed (safe): $e'); // Fail silently
    }
  }
}
