# AuroraDownloader Flutter app (Windows / Android / iOS)

Flutter app now downloads ordinary HTTP(S) files directly to a local folder. It
shows progress, supports cancellation, stores download history on-device, and
lets users share completed files with the operating system.

## Run

```bash
cd apps/flutter_app
flutter pub get
flutter run -d windows # or select a connected Android/iOS device
```

The Android, iOS, and Windows runners are included in the repository. Use
Flutter 3.50 or newer. Running the Windows target additionally requires Visual
Studio with the Desktop development with C++ workload; building or running the
iOS target requires macOS and Xcode.

Downloads are saved under `AuroraDownloader` in the platform's Downloads
directory when available, otherwise in the app documents directory. The
Downloads screen shows the resolved path, and completed files can be shared
through the native share sheet.

The app accepts direct HTTP and HTTPS file URLs. It does not extract media from
websites, use browser cookies, bypass DRM, or access private content. Local and
reserved network addresses, URL credentials, and unsafe file names are rejected.
Before each request, the app resolves and validates the host, then connects
directly to that validated address to prevent DNS rebinding. Proxy connections
are disabled so the checked destination cannot be replaced by a proxy.
History contains the complete download URL, including its query string, so
signed URLs can contain secrets and should be treated as sensitive. No
authentication cookies or browser sessions are collected.

Downloads run only while the app process is active. Android foreground-service
and iOS background `URLSession` support are not yet implemented; the operating
system may suspend or terminate long-running mobile downloads.

Run the app checks with:

```bash
flutter analyze
flutter test
flutter build apk --debug
```
