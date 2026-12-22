import 'package:flutter/material.dart';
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

  setUp(() {
    Kirora.resetForTesting();
    ElementRegistry.resetForTesting();
    calls = [];
    marks = [];
    answer = (_) => null;
    messenger.setMockMethodCallHandler(sdk, (c) async {
      calls.add(c);
      return answer(c);
    });
    messenger.setMockMethodCallHandler(elements, (c) async {
      marks.add(c);
      return null;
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
      'fontFamily': null, 'baseFontSize': null, 'borderRadius': 8, 'shadow': 'small', 'mode': 'system',
    });
  });

  test('actions and events are read, and a value from a later SDK is left out', () async {
    final actions = <KiroraInAppAction>[];
    final events = <KiroraInAppEvent>[];
    final k = Kirora(KiroraOptions(clientKey: 'k', logLevel: LogLevel.none, handleInAppAction: actions.add), channel: sdk);
    k.onInAppEvent.listen(events.add);
    await k.flush();
    expect(calls.where((c) => c.method == 'setInAppEvents').single.arguments, {'events': true, 'inbox': false});
    await native(sdk, 'inAppAction', {'action': 'open_chat', 'value': 'x', 'messageId': 'm', 'dispatchId': 'd'});
    await native(sdk, 'inAppEvent', {'type': 'clicked', 'messageId': 'm', 'dispatchId': 'd', 'componentId': 'b', 'extras': {'a': 'b'}});
    await native(sdk, 'inAppEvent', {'type': 'teleported', 'messageId': 'm', 'dispatchId': 'd'});
    expect(actions.single.action, 'open_chat');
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
    expect(lastMark()['visible'], false);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(lastMark()['visible'], true);
    await tester.pumpWidget(const SizedBox());
    expect(marks.last.method, 'remove');
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('an element in a hidden tab is hidden', (tester) async {
    Widget tabs(int index) => Directionality(
          textDirection: TextDirection.ltr,
          child: IndexedStack(index: index, children: const [
            SizedBox(width: 10, height: 10),
            KiroraElement(elementId: 'tab', child: SizedBox(width: 10, height: 10)),
          ]),
        );
    await tester.pumpWidget(tabs(0));
    expect(lastMark()['visible'], false);
    await tester.pumpWidget(tabs(1));
    expect(lastMark()['visible'], true);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a placement takes the height its message has', (tester) async {
    final created = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (c) async {
      created.add(c);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform_views, null));
    await tester.pumpWidget(const MaterialApp(
      home: Column(children: [KiroraPlacement(placementId: 'home_top'), Text('below', textDirection: TextDirection.ltr)]),
    ));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('below')).dy, 0);
    final id = (created.firstWhere((c) => c.method == 'create').arguments as Map)['id'];
    await native(MethodChannel('io.kirora.flutter/placement_$id'), 'height', 120.0);
    await tester.pump();
    expect(tester.getTopLeft(find.text('below')).dy, 120);
    expect(created.where((c) => c.method == 'create'), hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a placement ID Kirora would refuse draws nothing', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: KiroraPlacement(placementId: 'home top')));
    expect(find.byType(UiKitView), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
