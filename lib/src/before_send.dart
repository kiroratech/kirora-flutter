import 'options.dart';
import 'json.dart';

/// Runs the app's `beforeSend` on one event: on a detached copy, once, synchronously. A throw, an
/// answer JSON cannot hold, or a tracking call made from inside the hook drops the event; only the
/// kind of failure is reported, never the event.
class BeforeSendRunner {
  BeforeSendRunner(this.hook, {required this.onDrop});

  final BeforeSend? hook;

  /// `dropped` (the app returned null), `threw`, `unserializable` or `re-entry`.
  final void Function(String reason) onDrop;

  bool _running = false;

  /// The properties to send, or null when the event is dropped. [properties] is already this event's
  /// own JSON copy, so the hook is handed it without copying again.
  Map<String, Object?>? run(String name, Map<String, Object?> properties) {
    final hook = this.hook;
    if (hook == null) return properties;
    if (_running) {
      onDrop('re-entry');
      return null;
    }
    _running = true;
    try {
      final answer = hook(BeforeSendEvent(name: name, properties: properties, context: {}));
      if (answer == null) {
        onDrop('dropped');
        return null;
      }
      jsonMapSnapshot(answer.context); // Never sent, but an answer JSON can't hold drops the event.
      return jsonMapSnapshot(answer.properties);
    } on UnrepresentableValue {
      onDrop('unserializable');
      return null;
    } catch (_) {
      onDrop('threw');
      return null;
    } finally {
      _running = false;
    }
  }
}
