import 'dart:math' as math;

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

  @visibleForTesting
  static void resetForTesting() => _instance = null;

  static const _channel = MethodChannel('io.kirora.flutter/elements');

  final _elements = <int, _Element>{};
  int _lastKey = 0;
  bool _syncScheduled = false;

  int add(BuildContext context, String id) {
    final key = ++_lastKey;
    _elements[key] = _Element(context, id);
    _syncAfterNextFrame();
    return key;
  }

  void updateId(int key, String id) {
    _elements[key]?.id = id;
  }

  void remove(int key) {
    final element = _elements.remove(key);
    if (element?.lastSent != null) _send('remove', {'key': key});
  }

  /// After each frame that is drawn anyway: never asks for one.
  void _syncAfterNextFrame() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (_elements.isEmpty) return;
      sync();
      _syncAfterNextFrame();
    });
  }

  Future<void> sync() async {
    final sends = <Future<void>>[];
    for (final MapEntry(:key, value: element) in _elements.entries) {
      final current = (element.id, element.visibleRect());
      if (current == element.lastSent) continue;
      element.lastSent = current;
      final rect = current.$2;
      sends.add(
        _send('set', {
          'key': key,
          'id': element.id,
          'visible': rect != null,
          'x': rect?.left,
          'y': rect?.top,
          'width': rect?.width,
          'height': rect?.height,
        }),
      );
    }
    await Future.wait(sends);
  }

  /// Scrolls the element into view, for a tour that moves on to it. The plugin's view is in its
  /// new place before this answers, as the native SDK looks there next.
  Future<bool> scrollTo(String id) async {
    final matches = _elements.values.where((e) => e.id == id && e.context.mounted).toList();
    if (matches.isEmpty) return false;
    final element = matches.where((e) => e.isOnCurrentRoute).firstOrNull ?? matches.first;
    if (element.visibleRect() == null) {
      // Android's "remove animations" is the first of these, and iOS's Reduce Motion the second.
      final reduceMotion =
          (MediaQuery.maybeDisableAnimationsOf(element.context) ?? false) ||
          SchedulerBinding.instance.platformDispatcher.accessibilityFeatures.reduceMotion;
      await Scrollable.ensureVisible(
        element.context,
        alignment: 0.5,
        duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 250),
      );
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
  (String, Rect?)? lastSent;

  /// Its own route, and each one around it: a page opened on the root navigator covers a tab's
  /// navigator, whose own route is still current.
  bool get isOnCurrentRoute {
    for (BuildContext? at = context; at != null; at = _aroundNavigator(at)) {
      if (ModalRoute.isCurrentOf(at) == false) return false;
    }
    return true;
  }

  /// A context in the route around [context]'s navigator. Asking for a route makes the asker
  /// rebuild when the route changes: a navigator would rebuild all its pages, and an app's widget
  /// its own. A render widget with one child rebuilds nothing below it.
  static BuildContext? _aroundNavigator(BuildContext context) {
    BuildContext? found;
    context.findAncestorStateOfType<NavigatorState>()?.context.visitAncestorElements((element) {
      if (element is SingleChildRenderObjectElement) found = element;
      return found == null;
    });
    return found;
  }

  /// The part on screen, in the Flutter view's logical pixels. Null when there is none: scrolled
  /// away, in a hidden tab, or under another route.
  Rect? visibleRect() {
    if (!context.mounted || !isOnCurrentRoute) return null;
    return drawnRect(context);
  }
}

/// The part of [context]'s widget that is on screen, in the view's logical pixels: not what is
/// scrolled away or in a hidden tab. Null when there is none. Routes are the caller's to check.
/// With [minHeight], an empty widget is looked for where it would be.
Rect? drawnRect(BuildContext context, {double minHeight = 0}) {
  // An IndexedStack's hidden tabs: its render object doesn't say that it leaves them out.
  if (!Visibility.of(context)) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  var rect = Offset.zero & Size(box.size.width, math.max(minHeight, box.size.height));
  if (rect.isEmpty) return null;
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
