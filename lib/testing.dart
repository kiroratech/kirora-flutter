/// A stand-in for [Kirora] in your app's own tests, where there is no native SDK.
///
/// ```dart
/// import 'package:kirora_flutter/testing.dart';
///
/// final kirora = KiroraMock();
/// await myCheckout(kirora);
/// expect(kirora.tracked.single.name, 'Order Completed');
/// ```
///
/// Pass it wherever your app takes a [Kirora]. It records every call, answers with values you can
/// set, sends nothing and never throws unless you ask it to. Tracked events are handled as the real
/// SDK handles them: properties copied as JSON when tracked, `beforeSend` applied, and an event
/// with a value JSON can't hold dropped.
library;

import 'dart:async';

import 'package:flutter/services.dart' show MethodCall;

import 'kirora_flutter.dart';
import 'src/capture.dart';

export 'kirora_flutter.dart';

/// An event the app tracked through a [KiroraMock].
class TrackedEvent {
  const TrackedEvent(this.name, this.properties);

  final String name;
  final Map<String, Object?>? properties;

  @override
  String toString() => 'TrackedEvent($name, $properties)';
}

class KiroraMock implements Kirora {
  KiroraMock([this.options = const KiroraOptions(clientKey: 'kirora_pk_mock')]);

  @override
  final KiroraOptions options;

  /// Every call, in order, as `MethodCall(method, arguments)`.
  final calls = <MethodCall>[];

  /// The events tracked with [track] and [trackScreenView], as the SDK would store them: copied at
  /// capture, after `options.beforeSend`.
  final tracked = <TrackedEvent>[];

  late final _capture = EventCapture(options.beforeSend, onError: (_) {});

  @override
  bool isAvailable = true;

  /// Thrown by the next [identify] calls while set (a [UserTokenError], say).
  KiroraError? identifyError;

  /// Thrown by the next [setPushConsent] calls while set (a [KiroraApiError], say).
  KiroraError? pushConsentError;

  /// What [requestPushPermission] answers.
  PushPermission pushPermission = PushPermission.granted;

  /// What [getPushStatus] answers.
  PushStatus pushStatus = PushStatus.enabled;

  bool isIdentified = false;
  /// Off until [setTrackingConsent] when `options.requireTrackingConsent` is set, as in the SDK.
  late bool trackingConsent = !options.requireTrackingConsent;
  bool pushConsent = false;
  String? deviceId = 'mock-device';
  String? sessionId;
  String? pushToken;

  final _notificationClicks = StreamController<NotificationData>.broadcast();
  final _notificationsReceived = StreamController<NotificationData>.broadcast();

  /// Delivers a tap to [onNotificationClicked] listeners, as the native SDK would.
  void simulateNotificationClick(NotificationData data) => _notificationClicks.add(data);

  /// Delivers an arriving push to [onNotificationReceived] listeners.
  void simulateNotificationReceived(NotificationData data) => _notificationsReceived.add(data);

  /// While set, [showMessage] and the inbox calls that can fail throw it (a [KiroraApiError], say).
  KiroraError? inAppError;

  /// The inbox [onInboxChange] and [getInboxMessages] answer. Change it with [simulateInboxChange].
  KiroraInboxState inbox = const KiroraInboxState();

  final _inAppEvents = StreamController<KiroraInAppEvent>.broadcast();
  final _inboxChanges = StreamController<KiroraInboxState>.broadcast();

  /// Delivers what happened to a message to [onInAppEvent] listeners.
  void simulateInAppEvent(KiroraInAppEvent event) => _inAppEvents.add(event);

  /// Changes [inbox] and tells [onInboxChange] listeners.
  void simulateInboxChange(KiroraInboxState state) => _inboxChanges.add(inbox = state);

  /// Runs an app action, as a message would.
  void simulateInAppAction(KiroraInAppAction action) => options.handleInAppAction?.call(action);

  Future<void> _recordOrThrow(String method, [Object? arguments]) async {
    _record(method, arguments);
    final error = inAppError;
    if (error != null) throw error;
  }

  @override
  void pauseInApp() => _record('pauseInApp');

  @override
  void resumeInApp() => _record('resumeInApp');

  @override
  Future<void> showMessage(String campaignId) => _recordOrThrow('showMessage', {'campaignId': campaignId});

  @override
  Stream<KiroraInAppEvent> get onInAppEvent => _inAppEvents.stream;

  @override
  void openInbox() => _record('openInbox');

  @override
  void closeInbox() => _record('closeInbox');

  @override
  void setColorScheme(KiroraColorScheme scheme) => _record('setColorScheme', {'colorScheme': scheme});

  @override
  void setLanguage(String? language) => _record('setLanguage', {'language': language});

  @override
  void setInboxTheme(KiroraInboxTheme? theme) => _record('setInboxTheme', {'theme': theme});

  @override
  Stream<KiroraInboxState> get onInboxChange => Stream.multi((listener) {
        listener.add(inbox);
        final subscription = _inboxChanges.stream.listen(listener.add);
        listener.onCancel = subscription.cancel;
      }, isBroadcast: true);

  @override
  Future<List<KiroraInboxMessage>> getInboxMessages() async {
    _record('getInboxMessages');
    return inbox.messages;
  }

  @override
  Future<void> fetchNextInboxPage() => _recordOrThrow('fetchNextInboxPage');

  @override
  Future<void> markInboxMessageRead(String messageId, {bool read = true}) =>
      _recordOrThrow('markInboxMessageRead', {'messageId': messageId, 'read': read});

  @override
  Future<void> markAllInboxMessagesRead() => _recordOrThrow('markAllInboxMessagesRead');

  @override
  Future<void> deleteInboxMessage(String messageId) => _recordOrThrow('deleteInboxMessage', {'messageId': messageId});

  @override
  void openInboxMessage(String messageId, {KiroraInboxButtonType? button}) =>
      _record('openInboxMessage', {'messageId': messageId, 'button': button?.name});

  void _record(String method, [Object? arguments]) => calls.add(MethodCall(method, arguments));

  @override
  Future<void> identify([String? token]) async {
    _record('identify', {'token': token});
    final error = identifyError;
    if (error != null) throw error;
    isIdentified = true;
  }

  @override
  Future<void> logout() async {
    _record('logout');
    isIdentified = false;
    pushConsent = false;
  }

  @override
  void track(String name, [Map<String, Object?>? properties]) {
    _record('track', {'name': name});
    // As in the SDK: nothing is collected without consent, and beforeSend never sees it.
    if (!trackingConsent) return;
    final event = _capture.track(name, properties);
    if (event != null) tracked.add(TrackedEvent(name, event.properties));
  }

  @override
  void trackScreenView(String name) {
    _record('trackScreenView', {'name': name});
    if (!trackingConsent) return;
    final event = _capture.trackScreenView(name);
    if (event != null) tracked.add(TrackedEvent(EventCapture.screenViewed, event.properties));
  }

  @override
  void setTrackingConsent(bool granted) {
    _record('setTrackingConsent', {'granted': granted});
    trackingConsent = granted;
  }

  @override
  Future<void> setPushConsent(bool granted) async {
    _record('setPushConsent', {'granted': granted});
    final error = pushConsentError;
    if (error != null) throw error;
    pushConsent = granted;
  }

  @override
  Future<PushPermission> requestPushPermission() async {
    _record('requestPushPermission');
    return pushPermission;
  }

  @override
  Future<PushStatus> getPushStatus() async {
    _record('getPushStatus');
    return pushStatus;
  }

  @override
  Future<void> setPushEnabled(bool enabled) async {
    _record('setPushEnabled', {'enabled': enabled});
  }

  @override
  void destroy() => _record('destroy');

  @override
  Future<void> flush() async => _record('flush');

  @override
  Future<KiroraState> getState() async {
    _record('getState');
    return KiroraState(
      isInitialized: true,
      isIdentified: isIdentified,
      deviceId: deviceId,
      sessionId: sessionId,
      pushToken: pushToken,
      trackingConsent: trackingConsent,
      pushConsent: pushConsent,
      queuedEventCount: 0,
    );
  }

  @override
  Stream<NotificationData> get onNotificationClicked => _notificationClicks.stream;

  @override
  Stream<NotificationData> get onNotificationReceived => _notificationsReceived.stream;

  @override
  void onNewPushToken(String token) => _record('onNewPushToken', {'token': token});
}
