<img width="64" height="64" alt="icon" src="https://github.com/user-attachments/assets/64849ae3-1302-4e55-8a1b-ae0d82d76b2e" />

# GroundPipe

GroundPipe is a NewPipe inspired client for Newgrounds Audio Portal. In it's essence it's just a web wrapper that can parse Newgrounds for music and let's you build a listenable library from it. It does not need an account, all of your playlists, likes, subscriptions and other user data being local.

<img width="246" height="512" alt="1" src="https://github.com/user-attachments/assets/d128583e-faa0-4fdc-8ad6-a829d8efc97c" />
<img width="246" height="512" alt="2" src="https://github.com/user-attachments/assets/b34475a0-7a1d-430a-ad55-975f0bb1190b" />
<img width="246" height="512" alt="3" src="https://github.com/user-attachments/assets/beab3f43-ba6b-4a9d-87a0-7db39420acbd" />



## Features

- **Discover:** Artist pages, Featured, Latest, and Popular audio with by genre filters and search.
- **Recommendations:** experimental recommendation system that suggests music your favorite artists have liked.
- **Timeline:** recent music from artists you follow in the app.
- **Player:** audio streaming, playback options such as speed and pitch or per track volume gain, background listening.
- **Library:** local playlists and likes accessible anytime, even offline.
- **Offline caching and downloading:** pin a track to cache it for offline listening or simply download it through a context menu.

## Tech stack

- Flutter 3.35+ and Dart 3.9+ with Material 3
- Android Media3 for playback, media controls, and background audio
- C++ and Signalsmith Stretch for playback speed and pitch adjustment
- `http` and `html` for Newgrounds requests and HTML parsing
- `provider` for app state management
- `sqflite` for the local library, track metadata, and recommendations
- `webview_flutter` for Newgrounds access verification

## Build and run

Install Flutter 3.35 or newer, JDK 17 or newer, Android SDK Platform 36, Android NDK `28.0.12674087`, and CMake `3.22.1`.

```bash
flutter pub get
flutter run
flutter build apk --release
```

Run static analysis and tests:

```bash
flutter analyze
flutter test
```

## Disclaimers and notes

GroundPipe is not affiliated with or endorsed by Newgrounds. Music and other content remain the property of their respective creators and rights holders. Please follow Newgrounds' terms and each creator's licensing requirements.

Beware: this app is very much vibe coded. Make sure to to backup your data.

Thank you to G2961's NGAudio.

## License

Distributed under the [MIT License](LICENSE).
