import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kirora_flutter/src/elements.dart';
import 'package:kirora_flutter/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const sdk = MethodChannel('io.kirora.flutter/sdk');
  const elements = MethodChannel('io.kirora.flutter/elements');
  const codec = StandardMethodCodec();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late List<MethodCall> marks;
  late Object? Function(MethodCall) answer;
  late Object? Function(MethodCall) markAnswer;

  setUp(() {
    Kirora.resetForTesting();
    ElementRegistry.resetForTesting();
    calls = [];
    marks = [];
    answer = (_) => null;
    markAnswer = (_) => null;
    messenger.setMockMethodCallHandler(sdk, (c) async {
      calls.add(c);
      return answer(c);
    });
    messenger.setMockMethodCallHandler(elements, (c) async {
      marks.add(c);
      return markAnswer(c);
    });
  });
  tearDown(() {
    Kirora.resetForTesting();
    messenger.setMockMethodCallHandler(sdk, null);
    messenger.setMockMethodCallHandler(elements, null);
  });

  Future<Object?> native(MethodChannel channel, String method, [Object? arguments]) async {
    Object? out;
    await messenger.handlePlatformMessage(channel.name, codec.encodeMethodCall(MethodCall(method, arguments)),
        (reply) => out = reply == null ? null : codec.decodeEnvelope(reply));
    return out;
  }

  /// The native views Flutter asks for: their IDs, and what placements say about being drawn.
  ({List<Object?> created, List<Object?> drawn}) mockNativeViews() {
    final created = <Object?>[];
    final drawn = <Object?>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (c) async {
      if (c.method != 'create') return null;
      final id = (c.arguments as Map)['id'];
      created.add(id);
      final placement = MethodChannel('io.kirora.flutter/placement_$id');
      messenger.setMockMethodCallHandler(placement, (c) async {
        if (c.method == 'drawn') drawn.add(c.arguments);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(placement, null));
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform_views, null));
    return (created: created, drawn: drawn);
  }

  Map<Object?, Object?> inbox(int unread) => {
        'unreadCount': unread,
        'hasMore': true,
        'messages': [
          {
            'messageId': 'm1', 'dispatchId': 'd1', 'title': 'Hi', 'sentAt': 1000, 'read': false, 'deletable': true,
            'buttons': [{'title': 'Go', 'url': 'https://a.b'}],
          },
        ],
      };

  test('the in-app options reach the native SDK', () async {
    final k = Kirora(
      KiroraOptions(
        clientKey: 'k',
        logLevel: LogLevel.none,
        inApp: const KiroraInAppOptions(startPaused: true),
        linkSchemes: const {'mailto'},
        allowCustomHtml: true,
        handleInAppAction: (_) {},
        colorScheme: KiroraColorScheme.dark,
        language: 'pt-BR',
        inboxTheme: const KiroraInboxTheme(
          colors: {'accent': KiroraInboxColor('#112233')}, borderRadius: 8, shadow: KiroraInboxShadow.small),
      ),
      channel: sdk,
    );
    await k.flush();
    expect(calls.first.arguments, containsPair('inAppEnabled', true));
    expect(calls.first.arguments, containsPair('inAppStartPaused', true));
    expect(calls.first.arguments, containsPair('linkSchemes', ['mailto']));
    expect(calls.first.arguments, containsPair('allowCustomHtml', true));
    expect(calls.first.arguments, containsPair('hasInAppActionHandler', true));
    expect((calls.first.arguments as Map)['inboxTheme'], {
      'colors': {'accent': {'light': '#112233', 'dark': '#112233'}},
      'fontFamily': null, 'baseFontSize': null, 'borderRadius': 8, 'shadow': 'small',
      'mode': null, // not set: the inbox follows colorScheme
    });
    expect(calls.first.arguments, containsPair('colorScheme', 'dark'));
    expect(calls.first.arguments, containsPair('language', 'pt-BR'));
  });

  test('light and dark can change later, and an inbox mode of system is sent as set', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk)
      ..setColorScheme(KiroraColorScheme.light)
      ..setInboxTheme(const KiroraInboxTheme(mode: KiroraColorScheme.system));
    await k.flush();
    expect(calls.first.arguments, containsPair('colorScheme', 'system'));
    expect(calls.singleWhere((c) => c.method == 'setColorScheme').arguments, {'colorScheme': 'light'});
    final sent = calls.singleWhere((c) => c.method == 'setInboxTheme').arguments as Map;
    expect(sent['theme'], containsPair('mode', 'system'));
  });

  test('the language can change later, and null is sent to go back to the declared languages', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk)
      ..setLanguage('fr')
      ..setLanguage(null);
    await k.flush();
    expect([for (final c in calls) if (c.method == 'setLanguage') c.arguments], [
      {'language': 'fr'},
      {'language': null},
    ]);
  });

  test('inbox changes and a sign-out are sent in the order they are called', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    Future<void> change() => Future.wait([
          k.markInboxMessageRead('m'),
          k.markInboxMessageRead('m', read: false),
          k.markAllInboxMessagesRead(),
          k.deleteInboxMessage('m'),
          k.logout(),
        ]);
    await change(); // while it is being set up
    await change();
    final sent = [
      for (final c in calls)
        if (c.method.contains('Inbox') || c.method == 'logout')
          c.method == 'markInboxMessageRead' ? 'read ${(c.arguments as Map)['read']}' : c.method,
    ];
    const once = ['read true', 'read false', 'markAllInboxMessagesRead', 'deleteInboxMessage', 'logout'];
    expect(sent, [...once, ...once]);
  });

  test('actions and events are read, and a value from a later SDK is left out', () async {
    final actions = <KiroraInAppAction>[];
    final events = <KiroraInAppEvent>[];
    final k = Kirora(KiroraOptions(clientKey: 'k', logLevel: LogLevel.none, handleInAppAction: actions.add), channel: sdk);
    k.onInAppEvent.listen(events.add);
    await k.flush();
    expect(calls.where((c) => c.method == 'setInAppEvents').single.arguments, {'events': true, 'inbox': false});
    await native(sdk, 'inAppAction', {'action': 'open_chat', 'value': 'Pro + 10% & more', 'messageId': 'm', 'dispatchId': 'd'});
    await native(sdk, 'inAppEvent', {'type': 'clicked', 'messageId': 'm', 'dispatchId': 'd', 'componentId': 'b', 'extras': {'a': 'b'}});
    await native(sdk, 'inAppEvent', {'type': 'teleported', 'messageId': 'm', 'dispatchId': 'd'});
    expect(actions.single.action, 'open_chat');
    expect(actions.single.value, 'Pro + 10% & more');
    expect(events.single.type, KiroraInAppEventType.clicked);
    expect(events.single.extras, {'a': 'b'});
  });

  test('a second inbox listener hears the inbox at once', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    final first = <int>[], second = <int>[];
    final a = k.onInboxChange.listen((s) => first.add(s.unreadCount));
    await k.flush();
    await native(sdk, 'inboxChanged', inbox(3));
    final b = k.onInboxChange.listen((s) => second.add(s.unreadCount));
    await pumpEventQueue();
    expect(first, [3]);
    expect(second, [3]);
    await a.cancel();
    await b.cancel();
    await k.flush();
    expect(calls.where((c) => c.method == 'setInAppEvents').last.arguments, {'events': false, 'inbox': false});
  });

  test('after destroy() a new inbox listener does not hear the last inbox', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    k.onInboxChange.listen((_) {});
    await k.flush();
    await native(sdk, 'inboxChanged', inbox(3));
    k.destroy();
    expect(await k.onInboxChange.toList(), isEmpty);
  });

  test('an inbox update that arrives with no listener is not kept for the next one', () async {
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    final first = k.onInboxChange.listen((_) {});
    await k.flush();
    await first.cancel();
    await native(sdk, 'inboxChanged', inbox(3));
    final heard = <int>[];
    final second = k.onInboxChange.listen((s) => heard.add(s.unreadCount));
    await pumpEventQueue();
    expect(heard, isEmpty);
    await native(sdk, 'inboxChanged', inbox(1));
    await pumpEventQueue();
    expect(heard, [1]);
    await second.cancel();
  });

  test('an update from the client this one replaced is not heard', () async {
    final setup = Completer<Object?>();
    messenger.setMockMethodCallHandler(sdk, (c) => c.method == 'configure' ? setup.future : Future.value());
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    final heard = <int>[];
    final listener = k.onInboxChange.listen((s) => heard.add(s.unreadCount));
    await native(sdk, 'inboxChanged', inbox(3));
    setup.complete(null);
    await k.flush();
    await native(sdk, 'inboxChanged', inbox(1));
    await pumpEventQueue();
    expect(heard, [1]);
    await listener.cancel();
  });

  for (final level in [LogLevel.debug, LogLevel.error]) {
    test('what is left out is said in the ${level.name} log, without what it held', () async {
      final logs = <String>[];
      await runZoned(() async {
        final kirora = Kirora(KiroraOptions(clientKey: 'k', logLevel: level, handleInAppAction: (_) {}));
        final states = <KiroraInboxState>[];
        kirora.onInAppEvent.listen((_) {});
        kirora.onInboxChange.listen(states.add);
        await kirora.flush();
        await native(sdk, 'inAppAction', {'value': 'secret'});
        await native(sdk, 'inAppEvent', {'type': 'secret'});
        await native(sdk, 'inboxChanged', {
          'unreadCount': 'secret',
          'messages': [
            {'title': 'secret'},
            {'messageId': 'm1', 'sentAt': 'secret'},
          ],
        });
        await pumpEventQueue();
        expect(states.single.messages.single.messageId, 'm1');
      }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => logs.add(line)));
      expect(logs, hasLength(level == LogLevel.debug ? 3 : 0));
      expect(logs.join(), isNot(contains('secret')));
    });
  }

  test('inbox calls pass their errors on', () async {
    answer = (c) => switch (c.method) {
          'getInboxMessages' => inbox(1)['messages'],
          'deleteInboxMessage' => throw PlatformException(code: 'KIRORA_API_ERROR', message: 'no', details: {'status': 403}),
          _ => null,
        };
    final k = Kirora(const KiroraOptions(clientKey: 'k', logLevel: LogLevel.none), channel: sdk);
    final message = (await k.getInboxMessages()).single;
    expect(message.buttons.single.title, 'Go');
    expect(message.sentAt.millisecondsSinceEpoch, 1000);
    await expectLater(k.deleteInboxMessage('m1'), throwsA(isA<KiroraApiError>().having((e) => e.status, 'status', 403)));
    k.openInboxMessage('m1', button: KiroraInboxButtonType.secondary);
    await k.flush();
    expect(calls.firstWhere((c) => c.method == 'openInboxMessage').arguments, {'messageId': 'm1', 'button': 'secondary'});
  });

  test('the mock answers the inbox it was given', () async {
    final k = KiroraMock();
    k.simulateInboxChange(const KiroraInboxState(unreadCount: 2));
    expect((await k.onInboxChange.first).unreadCount, 2);
    k.inAppError = KiroraError('x');
    await expectLater(k.showMessage('c'), throwsA(isA<KiroraError>()));
  });

  Map<Object?, Object?> lastMark() => marks.lastWhere((m) => m.method == 'set').arguments as Map<Object?, Object?>;

  testWidgets('an element follows its widget, and hides when scrolled away or covered', (tester) async {
    final scroll = ScrollController();
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: Scaffold(
        body: SingleChildScrollView(
          controller: scroll,
          child: const Column(children: [
            SizedBox(height: 100),
            KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)),
            SizedBox(height: 3000),
          ]),
        ),
      ),
    ));
    expect(marks.first.method, 'reset');
    expect(lastMark(), {'key': 1, 'id': 'export', 'visible': true, 'x': 0.0, 'y': 100.0, 'width': 80.0, 'height': 40.0});
    scroll.jumpTo(50);
    await tester.pump();
    expect(lastMark()['y'], 50.0);
    scroll.jumpTo(120);
    await tester.pump();
    expect(lastMark(), containsPair('height', 20.0));
    scroll.jumpTo(1000);
    await tester.pump();
    expect(lastMark()['visible'], false);

    final scrolled = native(elements, 'scrollToElement', 'export');
    await tester.pumpAndSettle();
    expect(await scrolled, true);
    expect(lastMark()['visible'], true);
    expect(await native(elements, 'scrollToElement', 'other'), false);

    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(marks.last.method, 'remove');
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(lastMark()['visible'], true);
    await tester.pumpWidget(const SizedBox());
    expect(marks.last.method, 'remove');
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  const still = Align(
    alignment: Alignment.topLeft,
    child: KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)),
  );
  int sets() => marks.where((m) => m.method == 'set').length;

  for (final (reason, fail) in [
    ('there is no native view yet', (MethodCall _) => false),
    ('the update failed', (MethodCall _) => throw PlatformException(code: 'error')),
  ]) {
    testWidgets('an element that has not moved is sent again when $reason', (tester) async {
      markAnswer = (c) => c.method == 'set' ? fail(c) : null;
      await tester.pumpWidget(still);
      final first = lastMark();
      expect(sets(), 1);
      await tester.pump(const Duration(milliseconds: 250));
      expect(sets(), 2);
      markAnswer = (c) => c.method == 'set' ? true : null;
      await tester.pump(const Duration(milliseconds: 250));
      expect(sets(), 3);
      expect(lastMark(), first);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(sets(), 3, reason: 'it was placed');
    }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  }

  testWidgets('an element that is never placed does not keep the app drawing', (tester) async {
    markAnswer = (c) => c.method == 'set' ? false : null;
    await tester.pumpWidget(still);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(tester.binding.hasScheduledFrame, false);
    final before = sets();
    expect(before, 21);
    for (var i = 0; i < 10; i++) {
      tester.binding.scheduleFrame();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(sets(), before, reason: 'an app that keeps drawing does not send it on every frame');
    tester.binding.handleMetricsChanged();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(sets(), before + 4, reason: 'the Flutter view may be new, so it is tried again');
    await tester.pumpWidget(const SizedBox());
    expect(marks.last.method, 'remove');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('elements are sent again when the app comes back, and when the plugin asks', (tester) async {
    await tester.pumpWidget(still);
    expect(sets(), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(sets(), 2);
    await native(elements, 'sendAgain');
    await tester.pump();
    expect(sets(), 3);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('without the native SDK an element is not sent again', (tester) async {
    messenger.setMockMethodCallHandler(elements, null);
    await tester.pumpWidget(still);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, false);
    // A timer still waiting would fail this test, as it would an app's own.
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a tour scrolls without animation when the user has turned animations off', (tester) async {
    final scroll = ScrollController();
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MaterialApp(
        home: SingleChildScrollView(
          controller: scroll,
          child: const Column(children: [
            SizedBox(height: 3000),
            KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)),
          ]),
        ),
      ),
    ));
    final scrolled = native(elements, 'scrollToElement', 'export');
    await tester.pump();
    expect(scroll.offset, scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(await scrolled, true);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('a tour does not scroll a page that is covered', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: SingleChildScrollView(
        controller: scroll,
        child: const Column(children: [
          SizedBox(height: 3000),
          KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)),
        ]),
      ),
    ));
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(await native(elements, 'scrollToElement', 'export'), false);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(lastMark(), containsPair('visible', false));
    expect(marks.last.method, 'set', reason: 'there again, for the tour to ask for');
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('a tour does not scroll a hidden tab', (tester) async {
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
      home: IndexedStack(children: [
        const SizedBox(),
        SingleChildScrollView(
          controller: scroll,
          child: const Column(children: [
            SizedBox(height: 3000),
            KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)),
          ]),
        ),
      ]),
    ));
    expect(await native(elements, 'scrollToElement', 'export'), false);
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('an element in a nested navigator hides under a page on the root one', (tester) async {
    final root = GlobalKey<NavigatorState>();
    var builds = 0;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: root,
      home: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) {
            builds++;
            return const Center(child: KiroraElement(elementId: 'export', child: SizedBox(width: 80, height: 40)));
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final buildsBefore = builds;
    expect(lastMark()['visible'], true);
    root.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(marks.last.method, 'remove');
    root.currentState!.pop();
    await tester.pumpAndSettle();
    expect(lastMark()['visible'], true);
    expect(builds, buildsBefore, reason: 'the page is not rebuilt for the element');
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  for (final sliver in [false, true]) {
    testWidgets('on iOS an empty placement first in a ${sliver ? 'sliver' : 'list'} is still drawn', (tester) async {
      mockNativeViews();
      const placement = KiroraPlacement(placementId: 'home');
      await tester.pumpWidget(MaterialApp(
        home: sliver
            ? const CustomScrollView(slivers: [SliverToBoxAdapter(child: placement)])
            : ListView(children: const [placement, SizedBox(height: 100)]),
      ));
      await tester.pumpAndSettle();
      // iOS puts the native view in the window only once Flutter draws it.
      expect(tester.layers.whereType<PlatformViewLayer>(), hasLength(1));
      expect(tester.getSize(find.byType(KiroraPlacement)).height, lessThan(0.1));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('an element in a hidden tab is hidden', (tester) async {
    Widget tabs(int index) => Directionality(
          textDirection: TextDirection.ltr,
          child: IndexedStack(index: index, children: const [
            SizedBox(width: 10, height: 10),
            KiroraElement(elementId: 'tab', child: SizedBox(width: 10, height: 10)),
          ]),
        );
    await tester.pumpWidget(tabs(0));
    expect(sets(), 0);
    await tester.pumpWidget(tabs(1));
    expect(lastMark()['visible'], true);
    await tester.pumpWidget(tabs(0));
    expect(marks.last.method, 'remove');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a placement takes the height its message has', (tester) async {
    final created = mockNativeViews().created;
    await tester.pumpWidget(const MaterialApp(
      home: Column(children: [KiroraPlacement(placementId: 'home_top'), Text('below', textDirection: TextDirection.ltr)]),
    ));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('below')).dy, lessThan(0.1));
    await native(MethodChannel('io.kirora.flutter/placement_${created.single}'), 'height', 120.0);
    await tester.pump();
    expect(tester.getTopLeft(find.text('below')).dy, 120);
    expect(created, hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('on Android a placement hides while it is not drawn, but not under a dialog', (tester) async {
    final drawn = mockNativeViews().drawn;
    final nav = GlobalKey<NavigatorState>();
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: SingleChildScrollView(
        controller: scroll,
        child: const Column(children: [KiroraPlacement(placementId: 'home'), SizedBox(height: 3000)]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(drawn, isEmpty);
    showDialog<void>(context: nav.currentContext!, builder: (_) => const AlertDialog());
    await tester.pumpAndSettle();
    expect(drawn, isEmpty);
    nav.currentState!.pop();
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(drawn, [false]);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(drawn, [false, true]);
    scroll.jumpTo(1000);
    await tester.pumpAndSettle();
    expect(drawn, [false, true, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on Android a placement is told again when hiding it failed', (tester) async {
    final created = mockNativeViews().created;
    final drawn = <Object?>[];
    Widget tabs(int index) => MaterialApp(
          home: IndexedStack(index: index, children: const [
            Column(children: [KiroraPlacement(placementId: 'home')]),
            SizedBox(),
          ]),
        );
    await tester.pumpWidget(tabs(0));
    await tester.pumpAndSettle();
    messenger.setMockMethodCallHandler(MethodChannel('io.kirora.flutter/placement_${created.single}'), (c) async {
      if (c.method != 'drawn') return null;
      drawn.add(c.arguments);
      if (drawn.length == 1) throw PlatformException(code: 'error');
      return null;
    });
    await tester.pumpWidget(tabs(1));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      tester.binding.scheduleFrame();
      await tester.pump();
    }
    expect(drawn, [false, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on Android a placement in a hidden tab hides', (tester) async {
    final drawn = mockNativeViews().drawn;
    Widget tabs(int index) => MaterialApp(
          home: IndexedStack(index: index, children: const [
            Column(children: [KiroraPlacement(placementId: 'home')]),
            SizedBox(),
          ]),
        );
    await tester.pumpWidget(tabs(0));
    await tester.pumpAndSettle();
    await tester.pumpWidget(tabs(1));
    await tester.pumpAndSettle();
    expect(drawn, [false]);
    await tester.pumpWidget(tabs(0));
    await tester.pumpAndSettle();
    expect(drawn, [false, true]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on iOS an empty placement fits in a column that is already full', (tester) async {
    mockNativeViews();
    await tester.pumpWidget(const MaterialApp(
      home: Center(
        child: SizedBox(
          height: 200,
          child: Column(children: [SizedBox(height: 200), KiroraPlacement(placementId: 'home')]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final (level, logged) in [(null, true), (LogLevel.error, true), (LogLevel.none, false)]) {
    testWidgets('a placement ID Kirora would refuse draws nothing, log level ${level?.name}', (tester) async {
      final logs = <String?>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message);
      try {
        if (level != null) Kirora(KiroraOptions(clientKey: 'k', logLevel: level), channel: sdk);
        await tester.pumpWidget(const MaterialApp(home: KiroraPlacement(placementId: 'home top')));
      } finally {
        debugPrint = print;
      }
      expect(find.byType(UiKitView), findsNothing);
      expect(logs.where((l) => l!.contains('is not a placement ID')), hasLength(logged ? 1 : 0));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
