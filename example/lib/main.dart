import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kirora_flutter/kirora_flutter.dart';

/// Build-time settings, from `config.local.json` (git-ignored; copy `config.example.json`):
/// `flutter run --dart-define-from-file=config.local.json`.
/// A real app asks its own backend for the user token.
abstract final class Config {
  static const _apiUrl = String.fromEnvironment('apiUrl');
  static const apiUrl = _apiUrl == '' ? 'https://api.kirora.io' : _apiUrl;
  static const clientKey = String.fromEnvironment('clientKey');
  static const userToken = String.fromEnvironment('userToken');
  static const pushAppId = String.fromEnvironment('pushAppId');
  static const pushEnabled = bool.fromEnvironment('pushEnabled');
}

// One client for the whole app, created at startup.
late final Kirora kirora;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  kirora = Kirora(
    KiroraOptions(
      clientKey: Config.clientKey,
      apiUrl: Config.apiUrl,
      trackAppLifecycle: true,
      logLevel: LogLevel.debug,
      push: Config.pushEnabled
          ? const KiroraPushOptions(
              pushAppId: Config.pushAppId == '' ? null : Config.pushAppId,
            )
          : null,
      // Called when the SDK needs a (fresh) user token. Your backend signs it.
      fetchUserToken: () async =>
          Config.userToken.isEmpty ? null : Config.userToken,
      // Called when a message's button runs an action of this app's own.
      handleInAppAction: (action) =>
          debugPrint('In-app action: ${action.action} ${action.value ?? ''}'),
    ),
  );
  runApp(const ExampleApp());
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final tint = dark ? const Color(0xFF8AA2FF) : const Color(0xFF3550D6);
  return ThemeData(
    brightness: brightness,
    scaffoldBackgroundColor: dark ? Colors.black : const Color(0xFFF2F2F7),
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF3550D6),
          brightness: brightness,
        ).copyWith(
          primary: tint,
          surface: dark ? const Color(0xFF1C1C1E) : Colors.white,
          onSurface: dark ? Colors.white : const Color(0xFF111111),
          onSurfaceVariant: dark
              ? const Color(0xFF98989F)
              : const Color(0xFF6B6B73),
          outlineVariant: dark
              ? const Color(0xFF38383A)
              : const Color(0xFFE3E3E8),
          error: const Color(0xFFD93636),
        ),
  );
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kirora example',
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: const Home(),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  KiroraState? _state;
  PushStatus? _pushStatus;
  String _message = 'Ready.';
  ({String event, NotificationData data})? _lastPush;
  int _unread = 0;
  bool _paused = false;
  String _lastInApp = 'none';

  Timer? _poll;
  final _subscriptions = <StreamSubscription<Object?>>[];

  @override
  void initState() {
    super.initState();
    _subscriptions.addAll([
      kirora.onNotificationReceived.listen(
        (data) => setState(() => _lastPush = (event: 'received', data: data)),
      ),
      kirora.onNotificationClicked.listen(
        (data) => setState(() => _lastPush = (event: 'tapped', data: data)),
      ),
      kirora.onInboxChange.listen(
        (inbox) => setState(() => _unread = inbox.unreadCount),
      ),
      kirora.onInAppEvent.listen(
        (event) => setState(() => _lastInApp = event.type.name),
      ),
    ]);
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  Future<void> _refresh() async {
    final state = await kirora.getState();
    final pushStatus = await kirora.getPushStatus();
    if (mounted) {
      setState(() {
        _state = state;
        _pushStatus = pushStatus;
      });
    }
  }

  void _say(String message) => setState(() => _message = message);

  /// Runs an SDK call, reports its outcome and re-reads the state.
  Future<void> _run(String label, FutureOr<Object?> Function() work) async {
    try {
      final result = await work();
      if (mounted) _say('$label: ${result is String ? result : 'ok'}');
    } on KiroraError catch (e) {
      if (mounted) _say('$label: ${e.message}');
    } catch (e) {
      if (mounted) _say('$label: $e');
    }
    if (mounted) await _refresh();
  }

  void _signIn() => _run('Sign in', () async {
    if (Config.userToken.isEmpty) return 'no user token in config.local.json';
    await kirora.identify(Config.userToken);
    return null;
  });

  void _copy(String label, String value) {
    Clipboard.setData(ClipboardData(text: value));
    _say('$label copied');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 13, color: colors.onSurfaceVariant);
    final state = _state;
    final signedIn = state?.isIdentified ?? false;
    final lastPush = _lastPush;

    return Scaffold(
      // The outcome of the last action stays on screen, wherever the list is scrolled to.
      bottomNavigationBar: Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Text(_message, style: muted),
          ),
        ),
      ),
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 24,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        const Text(
                          'Kirora',
                          style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Flutter SDK $sdkVersion · ${Config.apiUrl.replaceFirst(RegExp('^https?://'), '')}',
                          style: muted,
                        ),
                      ],
                    ),
                  ),
                  const KiroraInboxButton(),
                ],
              ),

              // An inline message sent to `home_top` shows here. With none, it takes no room.
              const KiroraPlacement(placementId: 'home_top'),

              if (Config.clientKey.isEmpty)
                const Section(
                  title: 'Setup needed',
                  children: [
                    Note(
                      'No client key. Fill in config.local.json and run with --dart-define-from-file. See the README.',
                    ),
                  ],
                ),

              Section(
                title: 'Account',
                children: [
                  ValueRow('Status', signedIn ? 'Signed in' : 'Signed out'),
                  if (signedIn)
                    ActionRow(
                      'Sign out',
                      destructive: true,
                      onTap: () => _run('Sign out', () => kirora.logout()),
                    )
                  else
                    ActionRow('Sign in', onTap: _signIn),
                ],
              ),

              Section(
                title: 'Events',
                children: [
                  // A tooltip sent to `track_event` points here.
                  KiroraElement(
                    elementId: 'track_event',
                    child: ActionRow(
                      'Track event',
                      onTap: () => _run(
                        'Track event',
                        () => kirora.track('Button Tapped', {'screen': 'Home'}),
                      ),
                    ),
                  ),
                  ActionRow(
                    'Track screen view',
                    onTap: () => _run(
                      'Screen view',
                      () => kirora.trackScreenView('Home'),
                    ),
                  ),
                  ActionRow(
                    'Send queued events now',
                    onTap: () => _run('Flush', () => kirora.flush()),
                  ),
                  ValueRow('Queued', '${state?.queuedEventCount ?? 0}'),
                  if (!signedIn)
                    const Note('Events wait on this device until you sign in.'),
                ],
              ),

              Section(
                title: 'In-app messages',
                children: [
                  SwitchRow(
                    'Pause messages',
                    value: _paused,
                    onChanged: (on) {
                      setState(() => _paused = on);
                      _run(
                        'Pause messages',
                        () => on ? kirora.pauseInApp() : kirora.resumeInApp(),
                      );
                    },
                  ),
                  ValueRow('Last message event', _lastInApp),
                  ValueRow('Unread in the inbox', '$_unread'),
                  ActionRow(
                    'Open the inbox',
                    onTap: () =>
                        _run('Open the inbox', () => kirora.openInbox()),
                  ),
                ],
              ),

              Section(
                title: 'Consent',
                children: [
                  SwitchRow(
                    'Track behaviour',
                    value: state?.trackingConsent ?? false,
                    onChanged: (on) => _run(
                      'Tracking consent',
                      () => kirora.setTrackingConsent(on),
                    ),
                  ),
                ],
              ),

              Section(
                title: 'Push',
                children: [
                  ValueRow('Status', _pushStatus?.name ?? '…'),
                  ValueRow('Token', state?.pushToken, onCopy: _copy),
                  ActionRow(
                    'Ask for permission',
                    onTap: () => _run(
                      'Permission',
                      () async => (await kirora.requestPushPermission()).name,
                    ),
                  ),
                  SwitchRow(
                    'Marketing messages',
                    value: state?.pushConsent ?? false,
                    onChanged: signedIn
                        ? (on) => _run(
                            'Marketing consent',
                            () => kirora.setPushConsent(on),
                          )
                        : null,
                  ),
                  if (lastPush != null)
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Text(
                            'Last notification (${lastPush.event})',
                            style: const TextStyle(fontSize: 16),
                          ),
                          SelectableText(
                            const JsonEncoder.withIndent(
                              '  ',
                            ).convert(lastPush.data),
                            style: muted.copyWith(
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (!Config.pushEnabled)
                    const Note('Push is off in this build. See the README.'),
                ],
              ),

              Section(
                title: 'Device',
                children: [
                  ValueRow('Device ID', state?.deviceId, onCopy: _copy),
                  ValueRow('Session ID', state?.sessionId, onCopy: _copy),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class Section extends StatelessWidget {
  const Section({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        Material(
          color: colors.surface,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }
}

/// One line of a card, with the hairline under it.
class CardRow extends StatelessWidget {
  const CardRow({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
              width: 0.5,
            ),
          ),
        ),
        child: child,
      ),
    );
  }
}

/// A labelled value. With [onCopy], tapping it copies the value, for ids people paste into the dashboard.
class ValueRow extends StatelessWidget {
  const ValueRow(this.label, this.value, {super.key, this.onCopy});

  final String label;
  final String? value;
  final void Function(String label, String value)? onCopy;

  @override
  Widget build(BuildContext context) {
    final v = value;
    final copy = onCopy;
    return CardRow(
      onTap: v != null && copy != null ? () => copy(label, v) : null,
      child: Row(
        spacing: 16,
        children: [
          Text(label, style: const TextStyle(fontSize: 16)),
          Expanded(
            child: Text(
              v ?? '—',
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ActionRow extends StatelessWidget {
  const ActionRow(
    this.label, {
    super.key,
    required this.onTap,
    this.destructive = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CardRow(
      onTap: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: destructive ? colors.error : colors.primary,
        ),
      ),
    );
  }
}

class SwitchRow extends StatelessWidget {
  const SwitchRow(
    this.label, {
    super.key,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return CardRow(
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 16))),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class Note extends StatelessWidget {
  const Note(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
