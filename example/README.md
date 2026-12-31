# Kirora Flutter example

A small app that exercises the SDK: set up a key, identify, track events, show in-app messages and
the inbox, change consent and push settings, and watch the SDK's log.

```sh
flutter pub get
flutter run --dart-define=KIRORA_KEY=kirora_pk_... --dart-define=KIRORA_API=https://...
```

Both defines are optional; the Setup screen takes the same values. Push on Android needs your own
`android/app/google-services.json`, from a Firebase project with an Android app whose package name
is `io.kirora.flutter.example`. See the package README for the Android SDK setup.
