import 'dart:async';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';

class NotificationService {
  static final FirebaseMessaging _fcm = FirebaseMessaging.instance;

  static Future<void> initialize() async {
    // Request permissions for iOS
    NotificationSettings settings = await _fcm.requestPermission(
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
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      debugPrint('Got a message whilst in the foreground!');
      debugPrint('Message data: ${message.data}');

      if (message.notification != null) {
        debugPrint(
            'Message also contained a notification: ${message.notification}');
      }
    });

    // Handle token refresh
    _fcm.onTokenRefresh.listen((newToken) {
      _updateToken(newToken);
    });

    // Get initial token
    String? token = await _fcm.getToken();
    if (token != null) {
      await _updateToken(token);
    }
  }

  static Future<void> _updateToken(String token) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      try {
        await Supabase.instance.client
            .from('profiles')
            .update({'fcm_token': token}).eq('id', user.id);
        debugPrint('FCM Token updated successfully');
      } catch (e) {
        debugPrint('Error updating FCM token: $e');
      }
    }
  }

  static Future<void> _firebaseMessagingBackgroundHandler(
      RemoteMessage message) async {
    debugPrint("Handling a background message: ${message.messageId}");
  }

  /// Sends a push notification to a specific user via a server-side trigger (Edge Function).
  /// This is called by the driver app when an order is accepted.
  static Future<void> sendOrderAcceptedNotification({
    required String fcmToken,
    required String deliveryDate,
  }) async {
    // In a production environment, you would call a Supabase Edge Function:
    /*
    await Supabase.instance.client.functions.invoke('send-push-notification', body: {
      'to': fcmToken,
      'title': 'Your order has been accepted! 🎉',
      'body': 'Delivery scheduled for: $deliveryDate',
    });
    */
    debugPrint(
        'MOCK: Sending FCM to $fcmToken content: Delivery on $deliveryDate');
  }
}
