import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Tells the native SDK where each `KiroraElement` is, so a tooltip can point at it. A widget isn't
/// a native view: the plugin keeps an invisible one over each, and this moves or hides it after
/// every frame that changed something. On a channel of its own: elements outlive a Kirora instance.
class ElementRegistry with WidgetsBindingObserver {
  ElementRegistry._() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'scrollToElement':
          final id = call.arguments;
          return id is String && await scrollTo(id);
        case 'sendAgain':
          _sendAllAgain();
          return null;
        default:
          throw MissingPluginException();
      }
    });
    // A hot restart forgets the elements here, but not in the plugin.
    _send('reset');
  }

  static ElementRegistry? _instance;
  static ElementRegistry get instance => _instance ??= ElementRegistry._();

  @visibleForTesting
  static void resetForTesting() {
    _instance?._stop();
    _instance = null;
  }

  static const _channel = MethodChannel('io.kirora.flutter/elements');

  final _elements = <int, _Element>{};
  int _lastKey = 0;
  bool _syncScheduled = false;

  /// Runs while an element that couldn't be placed waits to be sent again. After [_maxRetries] in a
  /// row, it waits for the widget to move, a new element or a change to the Flutter view.
  Timer? _retry;
  int _retries = 0;
  static const _retryDelay = Duration(milliseconds: 250);
  static const _maxRetries = 20;

  int add(BuildContext context, String id) {
    if (_elements.isEmpty) WidgetsBinding.instance.addObserver(this);
    final key = ++_lastKey;
    _elements[key] = _Element(context, id);
    _syncAfterNextFrame();
    _sendUnplacedAgain();
    return key;
  }

  void updateId(int key, String id) {
    _elements[key]?.id = id;
  }

  void remove(int key) {
    _elements.remove(key);
    _send('remove', {'key': key});
    if (_elements.isEmpty) _stop();
  }

  void _stop() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _retry = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The Flutter view may be on a new screen, without the plugin's views.
    if (state == AppLifecycleState.resumed) _sendAllAgain();
  }

  @override
  void didChangeMetrics() {
    // The Flutter view may have just been added: what couldn't be placed can be now.
    _sendUnplacedAgain();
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
      final position = element.position;
      if (position == element.lastSent) continue;
      element.lastSent = position;
      sends.add(_place(key, element, position));
    }
    await Future.wait(sends);
  }

  Future<void> _place(int key, _Element element, _Position position) async {
    final (id, inFront, rect) = position;
    // Removed while its page is covered or its tab is hidden: a tour then waits for it, and asks for
    // the scroll once it's back.
    final placed = !inFront
        ? await _send('remove', {'key': key})
        : await _send('set', {
            'key': key,
            'id': id,
            'visible': rect != null,
            'x': rect?.left,
            'y': rect?.top,
            'width': rect?.width,
            'height': rect?.height,
          });
    // Removed or sent again since: that answer counts, not this one.
    if (_elements[key] != element || element.lastSent != position) return;
    element.isUnplaced = !placed;
    if (placed) {
      _retries = 0;
    } else if (_retry == null && _retries < _maxRetries) {
      _retries++;
      _retry = Timer(_retryDelay, () {
        _retry = null;
        _sendAgain((e) => e.isUnplaced);
      });
    }
  }

  void _sendUnplacedAgain() {
    _retries = 0;
    _sendAgain((e) => e.isUnplaced);
  }

  void _sendAllAgain() {
    _retries = 0;
    _sendAgain((_) => true);
  }

  /// Sends the elements [which] picks after the next frame, moved or not.
  void _sendAgain(bool Function(_Element element) which) {
    final elements = _elements.values.where(which).toList();
    if (elements.isEmpty) return;
    for (final element in elements) {
      element.lastSent = null;
    }
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Scrolls the element into view, for a tour that moves on to it. The plugin's view is in its
  /// new place before this answers, as the native SDK looks there next.
  Future<bool> scrollTo(String id) async {
    // Not on a covered page or in a hidden tab: it would scroll unseen, or once the user is back.
    final element = _elements.values.where((e) => e.id == id && e.isInFront).firstOrNull;
    if (element == null) return false;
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

  /// False when it failed, or the plugin has no Flutter view to put its own in yet.
  static Future<bool> _send(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments) != false;
    } on MissingPluginException {
      return true; // no native SDK here (web, desktop, a test): there's nothing to point at
    } catch (_) {
      return false;
    }
  }
}

/// An element's ID, whether its page and tab are in front, and the part of it on screen.
typedef _Position = (String, bool, Rect?);

class _Element {
  _Element(this.context, this.id);

  final BuildContext context;
  String id;

  /// Null when it must be sent, moved or not.
  _Position? lastSent;

  /// The plugin couldn't place it when last sent.
  bool isUnplaced = false;

  _Position get position {
    final inFront = isInFront;
    return (id, inFront, inFront ? drawnRect(context) : null);
  }

  bool get isInFront => context.mounted && isOnCurrentRoute && Visibility.of(context);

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
  Rect? visibleRect() => position.$3;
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
