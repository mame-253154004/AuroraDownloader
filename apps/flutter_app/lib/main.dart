import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'core/services/download_service.dart';
import 'features/about/about_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/home/home_page.dart';
import 'features/settings/settings_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final directory = await _resolveDownloadDirectory();
    final service = FileDownloadService(directory: directory);
    await service.initialize();
    runApp(AuroraApp(downloadService: service));
  } catch (error) {
    runApp(_StartupErrorApp(error: error));
  }
}

class AuroraApp extends StatefulWidget {
  const AuroraApp({super.key, required this.downloadService});

  final DownloadService downloadService;

  @override
  State<AuroraApp> createState() => _AuroraAppState();
}

class _AuroraAppState extends State<AuroraApp> {
  StreamSubscription<String>? _errorSubscription;
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _errorSubscription = widget.downloadService.watchErrors().listen((message) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _messengerKey.currentState?.showSnackBar(
          SnackBar(content: Text(message)),
        );
      });
    });
  }

  @override
  void dispose() {
    unawaited(_errorSubscription?.cancel());
    unawaited(widget.downloadService.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomePage(downloadService: widget.downloadService),
      DownloadsPage(downloadService: widget.downloadService),
      SettingsPage(downloadDirectory: widget.downloadService.downloadDirectory),
      const AboutPage(),
    ];

    return MaterialApp(
      title: 'AuroraDownloader',
      scaffoldMessengerKey: _messengerKey,
      home: Scaffold(
        appBar: AppBar(title: const Text('AuroraDownloader')),
        body: pages[_index],
        bottomNavigationBar: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: (index) => setState(() => _index = index),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.home), label: 'Home'),
            NavigationDestination(
              icon: Icon(Icons.download),
              label: 'Downloads',
            ),
            NavigationDestination(
              icon: Icon(Icons.privacy_tip),
              label: 'Privacy',
            ),
            NavigationDestination(icon: Icon(Icons.info), label: 'About'),
          ],
        ),
      ),
    );
  }
}

Future<Directory> _resolveDownloadDirectory() async {
  Directory? downloads;
  if (!Platform.isAndroid && !Platform.isIOS) {
    try {
      downloads = await getDownloadsDirectory();
    } on UnsupportedError {
      downloads = null;
    }
  }
  downloads ??= await getApplicationDocumentsDirectory();
  return Directory(
    '${downloads.path}${Platform.pathSeparator}AuroraDownloader',
  );
}

class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AuroraDownloader',
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'AuroraDownloader could not initialize its local download store.\n\n$error',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}
