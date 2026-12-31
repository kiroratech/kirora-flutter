import 'before_send.dart';
import 'json.dart';
import 'options.dart';

/// What happens to an event the app tracks before it leaves Dart: its properties copied as JSON at
/// the call ([copy]), then `beforeSend` ([release]) once tracking is known to be allowed. Shared by
/// the SDK and `KiroraMock`, so app tests see what production stores. Neither step throws. A tracking
/// call made from inside `beforeSend` is dropped by [copy], or the hook could call itself without end.
class EventCapture {
  EventCapture(BeforeSend? hook, {required void Function(String message) onError})
      : _onError = onError,
        _runner = BeforeSendRunner(hook, onDrop: (reason) {
          if (reason != 'dropped') onError('Event dropped: beforeSend failed ($reason).');
        });

  final void Function(String message) _onError;
  final BeforeSendRunner _runner;

  bool get hasHook => _runner.hook != null;

  /// `track()`'s copy, taken at the call: null when the event is dropped.
  PendingEvent? copy(String name, Map<String, Object?>? properties) {
    if (_isInsideHook()) return null;
    try {
      final props = jsonMapSnapshot(properties ?? const {});
      return PendingEvent._(name, props, hadProperties: properties != null, isScreenView: false);
    } on UnrepresentableValue catch (e) {
      _onError('Event dropped: a property cannot be sent as JSON (${e.category}).');
    } catch (e) {
      _onError('Event dropped: ${e.runtimeType}.');
    }
    return null;
  }

  /// `trackScreenView()`'s event, as `Screen Viewed`: null when it is dropped.
  PendingEvent? copyScreenView(String name) => _isInsideHook()
      ? null
      : PendingEvent._(screenViewed, jsonMapSnapshot({'name': name}), hadProperties: true, isScreenView: true);

  bool _isInsideHook() {
    if (_runner.isRunning) _onError('Event dropped: it was tracked from inside beforeSend.');
    return _runner.isRunning;
  }

  /// Runs `beforeSend` on [event]: null when it is dropped. [CapturedEvent.properties] is null when
  /// the app gave none and the hook added none.
  CapturedEvent? release(PendingEvent event) {
    try {
      // The copy is this event's own, so the hook gets it without a second copy.
      final p = _runner.run(event.name, event.properties);
      if (p == null) return null;
      return CapturedEvent(!event.hadProperties && p.isEmpty ? null : p);
    } catch (e) {
      _onError('Event dropped: ${e.runtimeType}.');
      return null;
    }
  }

  /// [copy] then [release], for a caller that knows tracking is allowed now.
  CapturedEvent? track(String name, Map<String, Object?>? properties) {
    final pending = copy(name, properties);
    return pending == null ? null : release(pending);
  }

  CapturedEvent? trackScreenView(String name) {
    final pending = copyScreenView(name);
    return pending == null ? null : release(pending);
  }

  static const screenViewed = 'Screen Viewed';
}

/// An event copied at the call, waiting for `beforeSend`.
class PendingEvent {
  PendingEvent._(this.name, this.properties, {required this.hadProperties, required this.isScreenView});

  final String name;
  final Map<String, Object?> properties;
  final bool hadProperties;
  final bool isScreenView;
}

class CapturedEvent {
  const CapturedEvent(this.properties);

  final Map<String, Object?>? properties;
}
