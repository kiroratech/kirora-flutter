import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'state.dart';
import 'capture.dart';
import 'elements.dart';
import 'errors.dart';
import 'in_app.dart';
import 'json.dart';
import 'options.dart';
import 'version.dart';

const kiroraChannelName = 'io.kirora.flutter/sdk';

/// Hands every call to the native Kirora SDK (Android, iOS) over a method channel. `fetchUserToken`
/// stays in Dart: the native SDK calls back into it over the same channel. There is one native client
/// per app, so once [stop]ped (replaced by a newer instance, or destroyed) this backend sends nothing.
class NativeBackend {
  final LogLevel _logLevel;

  /// This instance's native client. This handler takes over the channel before its `configure`
  /// reaches native, so a failure the old client reports in between carries the old generation and
  /// is dropped rather than signing out this one. Seeded from the clock so a hot restart, which
  /// resets Dart statics but not native, never reuses a number.
  final int _generation = ++_lastGeneration;
  static int _lastGeneration = DateTime.now().microsecondsSinceEpoch;

  /// With [available] false (no native SDK on this platform) nothing reaches the channel: every
  /// call is a safe no-op, and one error log says why.
  NativeBackend(KiroraOptions options, this._channel, {bool available = true})
      : _logLevel = options.logLevel,
        _consentByDefault = !options.requireTrackingConsent {
    _capture = EventCapture(options.beforeSend, onError: _logError);
    if (!available) {
      _becomeUnavailable();
      _configured = Future<void>.error(MissingPluginException())..ignore();
      return;
    }
    final fetchUserToken = options.fetchUserToken;
    final handleDeepLink = options.handleDeepLink;
    final push = options.push;
    final onForegroundNotification = push?.onForegroundNotification;
    final onAuthenticationFailed = options.onAuthenticationFailed;
    final handleInAppAction = options.handleInAppAction;
    ElementRegistry.instance; // Clears what a hot restart left in the plugin.
    // The native SDK calls back for the app's token, the foreground decision, taps and pushes.
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'fetchUserToken':
          if (fetchUserToken == null) throw MissingPluginException();
          String? token;
          try {
            token = await fetchUserToken();
          } catch (e) {
            throw PlatformException(code: 'FETCH_USER_TOKEN_FAILED', message: e.toString());
          }
          // No token is a failed fetch on both platforms, never an empty token sent to Kirora.
          if (token == null || token.isEmpty) {
            throw PlatformException(code: 'FETCH_USER_TOKEN_FAILED', message: 'fetchUserToken gave no token');
          }
          return token;
        case 'foregroundNotification':
          if (onForegroundNotification == null) return true;
          try {
            return await onForegroundNotification(_stringMap(call.arguments)) != false;
          } catch (e) {
            _logError('onForegroundNotification threw: ${e.runtimeType}');
            return true;
          }
        case 'handleDeepLink':
          final args = _mapOrEmpty(call.arguments);
          final link = args['url'];
          final url = link is String && link.isNotEmpty ? Uri.tryParse(link) : null;
          if (handleDeepLink == null) return false;
          if (url == null) {
            _logDebug('handleDeepLink not called: the link is not a valid address');
            return false;
          }
          // The native SDK has stopped waiting and opened the link itself: the app must not also.
          final deadline = args['deadline'];
          if (deadline is num && DateTime.now().millisecondsSinceEpoch > deadline) {
            _logDebug('handleDeepLink not called: the SDK stopped waiting and opened the link');
            return false;
          }
          try {
            return await handleDeepLink(url) == true;
          } catch (e) {
            _logError('handleDeepLink threw: ${e.runtimeType}');
            return false;
          }
        case 'authenticationFailed':
          final args = _mapOrEmpty(call.arguments);
          if (onAuthenticationFailed == null || args['generation'] != _generation) return null;
          final reason = AuthenticationFailureReason.values.where((r) => r.wireName == args['reason']).firstOrNull;
          if (reason == null) {
            _logDebug('onAuthenticationFailed not called: unknown reason ${args['reason']}');
            return null;
          }
          try {
            onAuthenticationFailed(reason);
          } catch (e) {
            _logError('onAuthenticationFailed threw: ${e.runtimeType}');
          }
        case 'inAppAction':
          final action = inAppActionFromWire(call.arguments);
          if (handleInAppAction == null) return null;
          if (action == null) {
            _logDebug('In-app action ignored: it has no name');
            return null;
          }
          try {
            handleInAppAction(action);
          } catch (e) {
            _logError('handleInAppAction threw: ${e.runtimeType}');
          }
        case 'inAppEvent':
          final event = inAppEventFromWire(call.arguments);
          if (event == null) {
            _logDebug('In-app event ignored: unknown type');
            return null;
          }
          _inAppEvents.add(event);
        case 'inboxChanged':
          // Sent before setup answered, it is from the client this one replaced; with no listener,
          // it would wait for the next one. Either could be an earlier user's.
          if (!_hasConfigured || !_inboxChanges.hasListener) return null;
          _inboxChanges.add(_lastInbox = inboxStateFromWire(call.arguments, _logDebug));
        case 'notificationClicked':
          _notificationClicks.add(_stringMap(call.arguments));
        case 'notificationReceived':
          _notificationsReceived.add(_stringMap(call.arguments));
        default:
          throw MissingPluginException();
      }
      return null;
    });
    final configured = _channel.invokeMethod<Object?>('configure', {
      'clientKey': options.clientKey.trim(),
      'apiUrl': options.apiUrl,
      'push': push != null,
      'pushAppId': push?.pushAppId,
      'requireTrackingConsent': options.requireTrackingConsent,
      'trackSessions': options.trackSessions,
      'trackAppLifecycle': options.trackAppLifecycle,
      'logLevel': options.logLevel.name,
      'hasTokenProvider': fetchUserToken != null,
      'smallIcon': push?.smallIcon,
      'accentColor': push?.accentColor,
      'defaultChannelId': push?.defaultChannelId,
      'defaultChannelName': push?.defaultChannelName,
      'hasForegroundHandler': onForegroundNotification != null,
      'hasDeepLinkHandler': handleDeepLink != null,
      'hasAuthenticationFailedHandler': onAuthenticationFailed != null,
      'inAppEnabled': options.inApp.enabled,
      'inAppStartPaused': options.inApp.startPaused,
      'linkSchemes': options.linkSchemes.toList(),
      'allowCustomHtml': options.allowCustomHtml,
      'hasInAppActionHandler': handleInAppAction != null,
      'inboxTheme': inboxThemeToWire(options.inboxTheme),
      'generation': _generation,
      'sdkVersion': sdkVersion,
    }).then((answer) {
      // The native SDK's tracking answer at setup: a remembered choice, or the default.
      final consent = _mapOrEmpty(answer)['trackingConsent'];
      _storedConsent = consent is bool ? consent : _consentByDefault;
    }, onError: (Object e) {
      if (e is MissingPluginException) {
        // The plugin isn't registered (an app's own unit tests): every later call is a no-op.
        _becomeUnavailable();
        throw e;
      }
      // Kept for the calls that throw (identify), so the app hears the real cause.
      final message = e is PlatformException ? (e.message ?? e.code) : '$e';
      _setupError = KiroraError('Kirora could not be set up: $message');
      _logError('native setup failed: $message');
    });
    // Setup's own turn ends before any call waiting behind it resumes.
    _configured = configured.whenComplete(() {
      _hasConfigured = true;
      _callsAhead--;
    })
      ..ignore();
  }

  /// False where there is no native Kirora SDK: every call does nothing.
  bool get isAvailable => _isAvailable;
  bool _isAvailable = true;

  static bool _loggedUnavailable = false;

  void _becomeUnavailable() {
    _isAvailable = false;
    if (_loggedUnavailable) return;
    _loggedUnavailable = true;
    _logError(unavailableMessage);
  }

  /// Logged once where there is no native Kirora SDK.
  static const unavailableMessage =
      "The native Kirora SDK isn't linked, so Kirora does nothing. It runs on Android and iOS: run the "
      "app there, and rebuild it after adding kirora_flutter. In your app's tests, use KiroraMock from "
      "package:kirora_flutter/testing.dart.";

  final MethodChannel _channel;
  late final Future<void> _configured;
  bool _hasConfigured = false;

  /// Setup, plus the calls still waiting for it. At 0 calls are sent at once, so one made just
  /// before a destroy() or a replacement still reaches the native SDK first.
  int _callsAhead = 1;

  /// Why the native SDK refused to set up, thrown by the calls whose failure the app hears.
  KiroraError? _setupError;

  /// Replaced by a newer instance, or destroyed: every call does nothing.
  bool _stopped = false;

  /// Whether tracking is allowed: the app's latest choice, else the native SDK's answer at setup
  /// (null until it answers). `beforeSend` never sees an event tracking doesn't allow.
  bool? get _trackingConsent => _latestConsent ?? _storedConsent;
  bool? _latestConsent;
  bool? _storedConsent;
  final bool _consentByDefault;

  /// The latest tracking choice not yet sent, waiting for setup: handed to the native SDK at once
  /// if this instance stops first, so a refusal is never lost to a replacement.
  bool? _unsentConsent;
  int _unsentConsentCount = 0;
  late final EventCapture _capture;

  void _logError(String message) {
    // ignore: avoid_print
    if (_logLevel != LogLevel.none) print('[Kirora] $message');
  }

  /// What went wrong, without the message: it could hold the app's data.
  static Object _kindOf(Object error) => error is PlatformException ? error.code : error.runtimeType;

  /// For what is left out or replaced by a default. Never says what it held.
  void _logDebug(String message) {
    // ignore: avoid_print
    if (_logLevel == LogLevel.debug) print('[Kirora] $message');
  }

  // Native events start with the first listener, so a tap that launched the app is delivered to it.
  late final StreamController<NotificationData> _notificationClicks =
      StreamController.broadcast(onListen: _syncNotificationListeners, onCancel: _syncNotificationListeners);
  late final StreamController<NotificationData> _notificationsReceived =
      StreamController.broadcast(onListen: _syncNotificationListeners, onCancel: _syncNotificationListeners);

  void _syncNotificationListeners() => _sendAndForget('setNotificationEvents', {
        'clicked': _notificationClicks.hasListener,
        'received': _notificationsReceived.hasListener,
      });

  late final StreamController<KiroraInAppEvent> _inAppEvents =
      StreamController.broadcast(onListen: _syncInAppListeners, onCancel: _syncInAppListeners);
  late final StreamController<KiroraInboxState> _inboxChanges = StreamController.broadcast(
    onListen: _syncInAppListeners,
    onCancel: () {
      _lastInbox = null;
      _syncInAppListeners();
    },
  );

  /// What the native SDK said last, for a listener that joins others: it only tells the first.
  KiroraInboxState? _lastInbox;

  void _syncInAppListeners() => _sendAndForget('setInAppEvents', {
        'events': _inAppEvents.hasListener,
        'inbox': _inboxChanges.hasListener,
      });

  Stream<KiroraInAppEvent> get onInAppEvent => _inAppEvents.stream;

  Stream<KiroraInboxState> get onInboxChange => Stream.multi((listener) {
        final last = _lastInbox;
        if (last != null) listener.add(last);
        final subscription = _inboxChanges.stream.listen(listener.add, onDone: listener.close);
        listener.onCancel = subscription.cancel;
      }, isBroadcast: true);

  void pauseInApp() => _sendAndForget('pauseInApp');

  void resumeInApp() => _sendAndForget('resumeInApp');

  Future<void> showMessage(String campaignId) => _sendOrThrow('showMessage', {'campaignId': campaignId});

  void openInbox() => _sendAndForget('openInbox');

  void closeInbox() => _sendAndForget('closeInbox');

  void setInboxTheme(KiroraInboxTheme? theme) => _sendAndForget('setInboxTheme', {'theme': inboxThemeToWire(theme)});

  Future<List<KiroraInboxMessage>> getInboxMessages() =>
      _sendOrFallback('getInboxMessages', null, const [], (a) => inboxMessagesFromWire(a, _logDebug));

  Future<void> fetchNextInboxPage() => _sendOrThrow('fetchNextInboxPage', null);

  Future<void> markInboxMessageRead(String messageId, bool read) =>
      _sendOrThrow('markInboxMessageRead', {'messageId': messageId, 'read': read});

  Future<void> markAllInboxMessagesRead() => _sendOrThrow('markAllInboxMessagesRead', null);

  Future<void> deleteInboxMessage(String messageId) => _sendOrThrow('deleteInboxMessage', {'messageId': messageId});

  void openInboxMessage(String messageId, KiroraInboxButtonType? button) =>
      _sendAndForget('openInboxMessage', {'messageId': messageId, 'button': button?.name});

  static Map<Object?, Object?> _mapOrEmpty(Object? arguments) => arguments is Map ? arguments : const {};

  static NotificationData _stringMap(Object? arguments) => {
        for (final e in _mapOrEmpty(arguments).entries)
          if (e.value != null) e.key.toString(): e.value.toString(),
      };

  Stream<NotificationData> get onNotificationClicked => _notificationClicks.stream;

  Stream<NotificationData> get onNotificationReceived => _notificationsReceived.stream;

  Future<void> identify([String? token]) => _sendOrThrow('identify', {'token': token});

  Future<void> setPushConsent(bool granted) => _sendOrThrow('setPushConsent', {'granted': granted});

  /// Sends [method] in call order, behind setup and any call still waiting for it, unless this
  /// instance has been stopped (replaced or destroyed): the one native client is then someone
  /// else's. With [surfaceSetupError], a refused setup is thrown instead. A [_DeferredCall] is built
  /// only when sent, and nothing is sent when it builds null.
  Future<T?> _send<T>(String method, [Object? arguments, bool surfaceSetupError = false]) async {
    if (_stopped) throw const _NotSent();
    if (_callsAhead > 0) {
      _callsAhead++;
      try {
        await _configured;
      } finally {
        _callsAhead--;
      }
      if (_stopped) throw const _NotSent();
    }
    // No native plugin, found by setup: nothing reaches the channel.
    if (!_isAvailable) throw MissingPluginException();
    final setupError = _setupError;
    if (surfaceSetupError && setupError != null) throw setupError;
    if (arguments is _DeferredCall) {
      final call = arguments.build() ?? (throw const _NotSent());
      return _channel.invokeMethod<T>(call.method, call.arguments);
    }
    return _channel.invokeMethod<T>(method, arguments);
  }

  /// A call that never fails: [fallback] when nothing was sent, there is no native SDK, or it failed.
  Future<R> _sendOrFallback<R>(String method, Object? arguments, R fallback, [R Function(Object? answer)? read]) async {
    try {
      final answer = await _send<Object?>(method, arguments);
      return read == null ? fallback : read(answer);
    } on _NotSent {
      return fallback;
    } on MissingPluginException {
      return fallback;
    } catch (e) {
      _logDebug('$method failed: ${_kindOf(e)}');
      return fallback;
    }
  }

  /// A call whose failure the app hears: the native SDK's error as [UserTokenError],
  /// [KiroraApiError] or [KiroraError] (a setup problem, or an instance that was destroyed or
  /// replaced, whose call would otherwise look done). Where there is no native SDK it does nothing.
  Future<void> _sendOrThrow(String method, Object? arguments) async {
    try {
      await _send<void>(method, arguments, true);
    } on _NotSent {
      if (!_isAvailable) return; // no native SDK: every call is a no-op
      throw KiroraError('$method was not sent: this Kirora instance was destroyed or replaced. '
          'Use the current one (Kirora.active).');
    } on MissingPluginException {
      return; // no native SDK: every call is a no-op, as the one error log said
    } on PlatformException catch (e) {
      throw _errorFromNative(e);
    }
  }

  static KiroraError _errorFromNative(PlatformException e) => switch (e.code) {
        'USER_TOKEN_ERROR' => UserTokenError(e.message ?? 'Could not obtain a user token', e),
        'KIRORA_API_ERROR' => _apiErrorFromNative(e),
        _ => KiroraError(e.message ?? e.code),
      };

  static KiroraApiError _apiErrorFromNative(PlatformException e) {
    final details = _mapOrEmpty(e.details);
    return KiroraApiError(
      intOrNull(details['status']) ?? 0,
      stringOrNull(details['code']),
      e.message ?? 'Kirora refused the call',
      retryAfterMs: intOrNull(details['retryAfterMs']),
    );
  }

  Future<void> _sendAndForget(String method, [Object? arguments]) => _sendOrFallback<void>(method, arguments, null);

  /// [_sendAndForget] for a call [build] makes once setup has answered, in call order; null sends nothing.
  void _sendAfterSetup(String method, MethodCall? Function() build) => _sendAndForget(method, _DeferredCall(build));

  /// Sent whatever this instance is waiting for, and also once it's replaced. Never fails.
  void _sendNow(String method, [Object? arguments]) {
    _channel.invokeMethod<void>(method, arguments).catchError((Object e) {
      if (e is! MissingPluginException) _logDebug('$method failed: ${_kindOf(e)}');
    });
  }

  /// Never fails.
  Future<void> logout() => _sendAndForget('logout');

  /// Never throws.
  void track(String name, [Map<String, Object?>? properties]) {
    if (!_canTrack) return;
    final event = _capture.copy(name, properties);
    if (event != null) _forward(event);
  }

  void trackScreenView(String name) {
    if (_canTrack) _forward(_capture.copyScreenView(name));
  }

  /// False when nothing may be tracked now: stopped, no native SDK, or tracking refused.
  bool get _canTrack => !_stopped && _isAvailable && _setupError == null && _trackingConsent != false;

  /// Runs beforeSend before the event crosses to the native SDK and is stored: at once when tracking
  /// is allowed, or, while setup hasn't said whether it is, once it has (still sent in call order).
  void _forward(PendingEvent event) {
    if (_trackingConsent == true) {
      final call = _releasedCall(event);
      if (call != null) _sendAndForget(call.method, call.arguments);
    } else {
      _sendAfterSetup('track', () => _storedConsent == true ? _releasedCall(event) : null);
    }
  }

  MethodCall? _releasedCall(PendingEvent event) {
    final kept = _capture.release(event);
    if (kept == null) return null;
    final p = kept.properties;
    // An unchanged screen view is the native SDK's own.
    if (event.isScreenView && p == null) return MethodCall('trackScreenView', {'name': event.properties['name']});
    return MethodCall('track', {'name': event.name, 'properties': p == null ? null : jsonEncode(p)});
  }

  void setTrackingConsent(bool granted) {
    if (_stopped) return;
    _latestConsent = granted;
    if (!_isAvailable) return;
    _unsentConsent = granted;
    _unsentConsentCount++;
    _sendAfterSetup('setTrackingConsent', () {
      if (--_unsentConsentCount == 0) _unsentConsent = null;
      return MethodCall('setTrackingConsent', {'granted': granted});
    });
  }

  /// Sends the choice still waiting for setup now, ahead of whatever this instance's stop lets
  /// through next (a destroy, a newer instance's setup), so the native SDK records it first.
  void _handOverConsent() {
    final choice = _unsentConsent;
    if (choice == null || !_isAvailable) return;
    _unsentConsent = null;
    _sendNow('setTrackingConsent', {'granted': choice});
  }

  Future<PushPermission> requestPushPermission() => _sendOrFallback(
        'requestPushPermission',
        null,
        PushPermission.unsupported,
        (a) => _named(PushPermission.values, a, PushPermission.unsupported),
      );

  Future<PushStatus> getPushStatus() => _sendOrFallback(
        'getPushStatus',
        null,
        PushStatus.unsupported,
        (a) => _named(PushStatus.values, a, PushStatus.unsupported),
      );

  T _named<T extends Enum>(List<T> values, Object? name, T fallback) {
    final value = values.where((v) => v.name == name).firstOrNull;
    if (value == null) _logDebug('Unknown answer "$name": taken as ${fallback.name}');
    return value ?? fallback;
  }

  /// Never fails: the native SDK logs its own errors.
  Future<void> setPushEnabled(bool enabled) => _sendAndForget('setPushEnabled', {'enabled': enabled});

  Future<void> flush() => _sendAndForget('flush');

  Future<KiroraState> getState() async {
    final state = await _sendOrFallback<Map<Object?, Object?>>('getState', null, const {}, (a) => a is Map ? a : const {});
    return KiroraState(
      isInitialized: state['isInitialized'] == true,
      isIdentified: state['isIdentified'] == true,
      deviceId: stringOrNull(state['deviceId']),
      sessionId: stringOrNull(state['sessionId']),
      pushToken: stringOrNull(state['pushToken']),
      trackingConsent: state['trackingConsent'] == true,
      pushConsent: state['pushConsent'] == true,
      queuedEventCount: intOrNull(state['queuedEventCount']) ?? 0,
    );
  }

  /// The device's token, not this client's: sent at once, also by a replaced instance or before
  /// setup (the native SDK keeps it for the next client).
  void onNewPushToken(String token) {
    if (_isAvailable) _sendNow('onNewPushToken', {'token': token});
  }

  /// Destroys the native client, unless this instance was already replaced: the client then is the
  /// newer instance's, and stays. Sent at once, not after setup, so it can't arrive after a newer
  /// instance's setup and destroy that instance's client.
  void destroy() {
    if (_stopped) return;
    _handOverConsent();
    if (_isAvailable) _sendNow('destroy');
    stop();
  }

  /// Stops this instance for good. The channel's handler is cleared only once, here, so a replaced
  /// instance's later destroy() never removes the newer instance's.
  void stop() {
    if (_stopped) return;
    _handOverConsent();
    _stopped = true;
    _channel.setMethodCallHandler(null);
    _notificationClicks.close();
    _notificationsReceived.close();
    _inAppEvents.close();
    _inboxChanges.close();
    // One user's messages: a listener added from here on must not hear them.
    _lastInbox = null;
  }
}

/// A call built when it is sent, after setup; null sends nothing.
class _DeferredCall {
  const _DeferredCall(this.build);

  final MethodCall? Function() build;
}

/// A call not sent because the instance was stopped.
class _NotSent implements Exception {
  const _NotSent();
}
