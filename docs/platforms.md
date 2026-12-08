# Platform support (Windows / Android / iOS)

## Windows
- Flutter's Windows runner hosts the app; downloads use Dart `HttpClient`.
- Files are saved in the user's Downloads directory when available.
- Build and run with `flutter run -d windows`; Visual Studio with Desktop
  development with C++ must be installed.

## Android
- Downloads run in the foreground app process and use app-private storage.
- Completed files can be shared through the Android share sheet.
- Android may suspend or terminate long-running downloads when the app is
  backgrounded. A foreground service and notification are not implemented yet.

## iOS
- Downloads run in the foreground app process and use the app Documents folder.
- Completed files can be shared with the iOS share sheet.
- Background `URLSession` support is not implemented yet; iOS may suspend or
  terminate a download when the app is backgrounded.
- No attempt will be made to bypass App Store policies.

## Shared behavior
- Only direct HTTP(S) file URLs are accepted. Website extraction, cookies,
  authentication sessions, DRM bypass, and private-content access are out of
  scope.
- URL credentials and local/reserved network targets are blocked. Redirect
  targets are validated again before being followed.
- Download history is stored locally as JSON by the active Flutter service.
  Complete URLs, including query parameters, are plaintext in that history.
