import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'elements.dart';
import 'kirora.dart';
import 'options.dart';

/// Where an inline in-app message goes in your screen. Kirora draws the message set for
/// [placementId] here; with none, it takes no space. Its height follows the message, so give it a
/// width, as a `Column` or `ListView` does.
class KiroraPlacement extends StatefulWidget {
  const KiroraPlacement({super.key, required this.placementId});

  /// The placement's ID from Kirora: 1 to 64 letters, digits, `_` or `-`.
  final String placementId;

  static final _validId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  @override
  State<KiroraPlacement> createState() => _KiroraPlacementState();
}

class _KiroraPlacementState extends State<KiroraPlacement> {
  MethodChannel? _channel;
  double _height = 0;
  bool _isDrawn = true;

  /// How often in a row the native view couldn't be told that.
  int _drawnFailures = 0;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android) _checkDrawnAfterNextFrame();
  }

  /// On Android the native view stays where it was when Flutter stops drawing it: under another
  /// page, in a hidden tab or scrolled away. Told so, it hides, and its message doesn't count as
  /// seen. Under a dialog it is still drawn, and stays. (iOS takes the view out of the window.)
  /// Checked after each frame that is drawn anyway: never asks for one.
  void _checkDrawnAfterNextFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A page fully covered by another has its tickers off.
      final isDrawn =
          TickerMode.getValuesNotifier(context).value.enabled && drawnRect(context, minHeight: 1) != null;
      if (_channel != null && isDrawn != _isDrawn) {
        _isDrawn = isDrawn;
        _tellDrawn();
      }
      _checkDrawnAfterNextFrame();
    });
  }

  Future<void> _tellDrawn() async {
    final channel = _channel;
    final isDrawn = _isDrawn;
    try {
      await channel?.invokeMethod<void>('drawn', isDrawn);
      _drawnFailures = 0;
    } on MissingPluginException {
      // No native view: a test, or one that is gone.
    } catch (_) {
      // The view is still as it was: the next frame tells it again, a few times at most.
      if (channel == _channel && isDrawn == _isDrawn && ++_drawnFailures <= 5) _isDrawn = !isDrawn;
    }
  }

  void _onViewCreated(int viewId) {
    _channel?.setMethodCallHandler(null);
    final channel = _channel = MethodChannel('io.kirora.flutter/placement_$viewId');
    channel.setMethodCallHandler((call) async {
      final height = call.arguments;
      if (call.method != 'height' || height is! num || !mounted || channel != _channel) return;
      if (height.toDouble() != _height) setState(() => _height = math.max(0, height.toDouble()));
    });
    // The message may have been drawn before this was listening.
    channel.invokeMethod<void>('ready').catchError((Object _) {});
    if (!_isDrawn) _tellDrawn();
  }

  @override
  void didUpdateWidget(KiroraPlacement oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another placement is another native view (the key below): it starts empty.
    if (oldWidget.placementId != widget.placementId) _height = 0;
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!KiroraPlacement._validId.hasMatch(widget.placementId)) {
      assert(() {
        // Said when Kirora isn't set up yet too: it is the app's mistake either way.
        if (Kirora.active?.options.logLevel != LogLevel.none) {
          debugPrint('[Kirora] "${widget.placementId}" is not a placement ID: use 1 to 64 letters, digits, _ or -');
        }
        return true;
      }());
      return const SizedBox.shrink();
    }
    if (!_isNativePlatform) return const SizedBox.shrink();
    // Android creates no native view for an empty size, and a message can't arrive without one: the
    // view is never under 1 pixel high, though it takes no space in the layout.
    final viewHeight = math.max(1.0, _height);
    // iOS puts the view in the window only once Flutter draws it, and a list doesn't draw a first
    // item with no height. Less than Flutter counts as an overflow, but not nothing.
    final height =
        defaultTargetPlatform == TargetPlatform.iOS ? math.max(precisionErrorTolerance / 2, _height) : _height;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: viewHeight,
        maxHeight: viewHeight,
        child: _NativeView(
          key: ValueKey(widget.placementId),
          type: 'io.kirora.flutter/placement',
          params: {'placementId': widget.placementId},
          onCreated: _onViewCreated,
          // A row in the message may scroll sideways. Up and down stays with the app's own list.
          gestures: {Factory(HorizontalDragGestureRecognizer.new)},
        ),
      ),
    );
  }
}

/// Kirora's inbox button, with the workspace's icon and unread count. It opens the inbox panel, as
/// `openInbox()` does. It draws nothing while nobody is signed in or in-app messages are off.
class KiroraInboxButton extends StatelessWidget {
  const KiroraInboxButton({super.key});

  @override
  Widget build(BuildContext context) => _isNativePlatform
      ? const SizedBox.square(dimension: 48, child: _NativeView(type: 'io.kirora.flutter/inbox_button'))
      : const SizedBox.shrink();
}

/// Kirora's inbox list, for a screen or tab of your own. It fills the space it's given, so in a
/// `Column` put it in an `Expanded`. It draws nothing while nobody is signed in or in-app messages
/// are off.
class KiroraInbox extends StatelessWidget {
  const KiroraInbox({super.key});

  @override
  Widget build(BuildContext context) => _isNativePlatform
      ? _NativeView(
          type: 'io.kirora.flutter/inbox',
          // The list scrolls and refreshes by itself.
          gestures: {Factory(VerticalDragGestureRecognizer.new)},
        )
      : const SizedBox.shrink();
}

/// Marks [child] as something a tooltip can point at, by the [elementId] set in Kirora.
///
/// A tooltip waits until the widget is on screen. In a lazy list (`ListView.builder`), a tour can
/// only scroll to a widget the list has already built.
class KiroraElement extends StatefulWidget {
  const KiroraElement({super.key, required this.elementId, required this.child});

  final String elementId;
  final Widget child;

  @override
  State<KiroraElement> createState() => _KiroraElementState();
}

class _KiroraElementState extends State<KiroraElement> {
  int? _key;

  @override
  void initState() {
    super.initState();
    if (_isNativePlatform) _key = ElementRegistry.instance.add(context, widget.elementId);
  }

  @override
  void didUpdateWidget(KiroraElement oldWidget) {
    super.didUpdateWidget(oldWidget);
    final key = _key;
    if (key != null && oldWidget.elementId != widget.elementId) ElementRegistry.instance.updateId(key, widget.elementId);
  }

  @override
  void dispose() {
    final key = _key;
    if (key != null) ElementRegistry.instance.remove(key);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

bool get _isNativePlatform =>
    !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

class _NativeView extends StatelessWidget {
  const _NativeView({super.key, required this.type, this.params, this.onCreated, this.gestures = const {}});

  final String type;
  final Map<String, Object?>? params;
  final void Function(int viewId)? onCreated;
  final Set<Factory<OneSequenceGestureRecognizer>> gestures;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return UiKitView(
        viewType: type,
        layoutDirection: direction,
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: onCreated,
        gestureRecognizers: gestures,
      );
    }
    // Not AndroidView: it can fall back to a virtual display, a window of its own in which the SDK
    // can't tell whether a message is in view.
    return PlatformViewLink(
      viewType: type,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: gestures,
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (link) {
        final controller = PlatformViewsService.initSurfaceAndroidView(
          id: link.id,
          viewType: type,
          layoutDirection: direction,
          creationParams: params,
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => link.onFocusChanged(true),
        )..addOnPlatformViewCreatedListener(link.onPlatformViewCreated);
        if (onCreated case final created?) controller.addOnPlatformViewCreatedListener(created);
        return controller..create();
      },
    );
  }
}
