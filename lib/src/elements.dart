import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Tells the native SDK where each `KiroraElement` is, so a tooltip can point at it. A widget isn't
/// a native view: the plugin keeps an invisible one over each, and this moves or hides it after
/// every frame that changed something. On a channel of its own: elements outlive a Kirora instance.
class ElementRegistry {
  ElementRegistry._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'scrollToElement') throw MissingPluginException();
      final id = call.arguments;
      return id is String && await scrollTo(id);
    });
    // A hot restart forgets the elements here, but not in the plugin.
    _send('reset');
  }

  static ElementRegistry? _instance;
  static ElementRegistry get instance => _instance ??= ElementRegistry._();

  /// For tests.
  static void resetForTesting() => _instance = null;

  static const _channel = MethodChannel('io.kirora.flutter/elements');

  final _elements = <int, _Element>{};
  int _lastKey = 0;
  bool _listening = false;

  int add(BuildContext context, String id) {
    final key = ++_lastKey;
    _elements[key] = _Element(context, id);
    _listen();
    return key;
  }

  void rename(int key, String id) {
    _elements[key]?.id = id;
  }

  void remove(int key) {
    final element = _elements.remove(key);
    if (element?.sent != null) _send('remove', {'key': key});
  }

  /// After each frame that is drawn anyway: never asks for one.
  void _listen() {
    if (_listening) return;
    _listening = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _listening = false;
      if (_elements.isEmpty) return;
      sync();
      _listen();
    });
  }

  Future<void> sync() async {
    final sent = <Future<void>>[];
    for (final MapEntry(:key, value: element) in _elements.entries) {
      final now = (element.id, element.visibleRect());
      if (now == element.sent) continue;
      element.sent = now;
      final rect = now.$2;
      sent.add(_send('set', {
        'key': key,
        'id': element.id,
        'visible': rect != null,
        'x': rect?.left,
        'y': rect?.top,
        'width': rect?.width,
        'height': rect?.height,
      }));
    }
    await Future.wait(sent);
  }

  /// Scrolls the element into view, for a tour that moves on to it. The plugin's view is in its
  /// new place before this answers, as the native SDK looks there next.
  Future<bool> scrollTo(String id) async {
    final found = _elements.values.where((e) => e.id == id && e.context.mounted).toList();
    if (found.isEmpty) return false;
    final element = found.where((e) => e.onCurrentRoute).firstOrNull ?? found.first;
    if (element.visibleRect() == null) {
      await Scrollable.ensureVisible(element.context, alignment: 0.5, duration: const Duration(milliseconds: 250));
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
    }
    await sync();
    return element.context.mounted && element.visibleRect() != null;
  }

  static Future<void> _send(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (_) {
      // No native SDK here (web, desktop, a test): there's nothing to point at.
    }
  }
}

class _Element {
  _Element(this.context, this.id);

  final BuildContext context;
  String id;
  (String, Rect?)? sent;

  bool get onCurrentRoute => ModalRoute.of(context)?.isCurrent ?? true;

  /// The part on screen, in the Flutter view's logical pixels. Null when there is none: scrolled
  /// away, in a hidden tab, or under another route.
  Rect? visibleRect() {
    if (!context.mounted || !onCurrentRoute || !Visibility.of(context)) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) return null;
    var rect = Offset.zero & box.size;
    RenderObject child = box;
    for (var parent = child.parent; parent != null; parent = child.parent) {
      if (!parent.paintsChild(child)) return null;
      final clip = parent.describeApproximatePaintClip(child);
      final transform = Matrix4.identity();
      parent.applyPaintTransform(child, transform);
      // The view's own transform is to physical pixels.
      if (parent is! RenderView) rect = MatrixUtils.transformRect(transform, rect);
      if (clip != null) rect = rect.intersect(clip);
      if (rect.width <= 0 || rect.height <= 0) return null;
      if (parent is RenderView) rect = rect.intersect(Offset.zero & parent.size);
      child = parent;
    }
    return rect.width <= 0 || rect.height <= 0 ? null : rect;
  }
}
