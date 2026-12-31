# Kirora Flutter example

A single-screen app that exercises the SDK: sign in, track events and screens, in-app messages, the inbox,
consent, and push. It matches the React Native and Android examples. All the SDK code is in
[`lib/main.dart`](lib/main.dart).

## Run

1. Configure the app:

   ```sh
   cp config.example.json config.local.json
   ```

   Set `apiUrl` and your workspace's public `clientKey` in `config.local.json` (it is git-ignored).

2. Mint a test user token. The token secret stays on your machine and never goes in the app; in a real app your
   backend signs this token:

   ```sh
   KIRORA_TOKEN_SECRET=<token secret> node scripts/mint-token.js test-user-1
   ```

3. Run it:

   ```sh
   flutter run --dart-define-from-file=config.local.json
   ```

## In-app messages

Sign in, then send the test user a message from Kirora while the app is open. Banners, modals and full-screen
messages show on their own. For the others, use these IDs:

| Message | ID | Where it shows |
| --- | --- | --- |
| Inline | `home_top` | Below the title |
| Tooltip | `track_event` | On the "Track event" button |

The bell at the top opens the inbox.

## Push

1. Register an Android app with package `io.kirora.flutter.example` in your Firebase project.
2. Put its `google-services.json` in `android/app/`.
3. Set `pushEnabled` to `true` in `config.local.json`.
4. Add the Firebase service account key to the push app in your Kirora workspace so it can send, and copy that
   app's App ID into `pushAppId` in `config.local.json`. The SDK needs it when the workspace has more than one
   Android push app.
5. Rebuild.

See the package README for the Android SDK and iOS setup.
