import 'dart:async';

import 'package:flutter/services.dart';

import 'in_app.dart';

/// Calls to the native SDK, in call order and behind its setup.
abstract interface class NativeCalls {
  /// Never fails.
  Future<void> sendAndForget(String method, [Object? arguments]);

  /// A call whose failure the app hears: the native SDK's error as `UserTokenError`,
  /// `KiroraApiError` or `KiroraError` (a setup problem, or an instance that was destroyed or
  /// replaced, whose call would otherwise look done). Where there is no native SDK it does nothing.
  Future<void> sendOrThrow(String method, Object? arguments);

  /// A call that never fails: [fallback] when nothing was sent, there is no native SDK, or it failed.
  Future<R> sendOrFallback<R>(String method, Object? arguments, R fallback, [R Function(Object? answer)? read]);

  void logError(String message);

  /// For what is left out or replaced by a default. Never says what it held.
  void logDebug(String message);
}

/// The in-app message and inbox part of the native backend.
class NativeInApp {
  NativeInApp(this._calls, this._handleInAppAction);

  final NativeCalls _calls;
  final void Function(KiroraInAppAction action)? _handleInAppAction;

  late final StreamController<KiroraInAppEvent> _events =
      StreamController.broadcast(onListen: _syncListeners, onCancel: _syncListeners);
  late final StreamController<KiroraInboxState> _inboxChanges = StreamController.broadcast(
    onListen: _syncListeners,
    onCancel: () {
      _lastInbox = null;
      _syncListeners();
    },
  );

  /// What the native SDK said last, for a listener that joins others: it only tells the first.
  KiroraInboxState? _lastInbox;

  void _syncListeners() => _calls.sendAndForget('setInAppEvents', {
        'events': _events.hasListener,
        'inbox': _inboxChanges.hasListener,
      });

  /// What the native SDK says about messages and the inbox. False when [call] is something else.
  bool handle(MethodCall call, {required bool isSetUp}) {
    switch (call.method) {
      case 'inAppAction':
        final handleInAppAction = _handleInAppAction;
        if (handleInAppAction == null) return true;
        final action = inAppActionFromWire(call.arguments);
        if (action == null) {
          _calls.logDebug('In-app action ignored: it has no name');
          return true;
        }
        try {
          handleInAppAction(action);
        } catch (e) {
          _calls.logError('handleInAppAction threw: ${e.runtimeType}');
        }
      case 'inAppEvent':
        final event = inAppEventFromWire(call.arguments);
        if (event == null) {
          _calls.logDebug('In-app event ignored: unknown type');
          return true;
        }
        _events.add(event);
      case 'inboxChanged':
        // Before setup, it is from the client this one replaced; with no listener, it would wait
        // for the next one. Either could be an earlier user's.
        if (!isSetUp || !_inboxChanges.hasListener) return true;
        _inboxChanges.add(_lastInbox = inboxStateFromWire(call.arguments, _calls.logDebug));
      default:
        return false;
    }
    return true;
  }

  Stream<KiroraInAppEvent> get onInAppEvent => _events.stream;

  Stream<KiroraInboxState> get onInboxChange => Stream.multi((listener) {
        final last = _lastInbox;
        if (last != null) listener.add(last);
        final subscription = _inboxChanges.stream.listen(listener.add, onDone: listener.close);
        listener.onCancel = subscription.cancel;
      }, isBroadcast: true);

  void pauseInApp() => _calls.sendAndForget('pauseInApp');

  void resumeInApp() => _calls.sendAndForget('resumeInApp');

  Future<void> showMessage(String campaignId) => _calls.sendOrThrow('showMessage', {'campaignId': campaignId});

  void openInbox() => _calls.sendAndForget('openInbox');

  void closeInbox() => _calls.sendAndForget('closeInbox');

  void setColorScheme(KiroraColorScheme scheme) =>
      _calls.sendAndForget('setColorScheme', {'colorScheme': scheme.name});

  void setLanguage(String? language) => _calls.sendAndForget('setLanguage', {'language': language});

  void setInboxTheme(KiroraInboxTheme? theme) =>
      _calls.sendAndForget('setInboxTheme', {'theme': inboxThemeToWire(theme)});

  Future<List<KiroraInboxMessage>> getInboxMessages() => _calls.sendOrFallback(
      'getInboxMessages', null, const [], (a) => inboxMessagesFromWire(a, _calls.logDebug));

  Future<void> fetchNextInboxPage() => _calls.sendOrThrow('fetchNextInboxPage', null);

  Future<void> markInboxMessageRead(String messageId, bool read) =>
      _calls.sendOrThrow('markInboxMessageRead', {'messageId': messageId, 'read': read});

  Future<void> markAllInboxMessagesRead() => _calls.sendOrThrow('markAllInboxMessagesRead', null);

  Future<void> deleteInboxMessage(String messageId) =>
      _calls.sendOrThrow('deleteInboxMessage', {'messageId': messageId});

  void openInboxMessage(String messageId, KiroraInboxButtonType? button) =>
      _calls.sendAndForget('openInboxMessage', {'messageId': messageId, 'button': button?.name});

  void close() {
    _events.close();
    _inboxChanges.close();
    // One user's messages: a listener added from here on must not hear them.
    _lastInbox = null;
  }
}
