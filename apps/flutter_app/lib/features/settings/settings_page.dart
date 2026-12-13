import 'package:material_ui/material_ui.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.downloadDirectory});

  final String downloadDirectory;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Settings / Privacy', style: TextStyle(fontSize: 20)),
          const SizedBox(height: 12),
          const Text('• Telemetry: Disabled (local-first design).'),
          const Text('• Downloads and history are stored on this device.'),
          const Text(
            '• Download URLs, including query parameters, are stored in history.',
          ),
          const Text(
            '• Cookies and browser sessions are never collected or stored.',
          ),
          const Text(
            '• Unsupported scope: DRM bypass, cookie theft, unauthorized access.',
          ),
          const SizedBox(height: 12),
          const Text(
            'Download folder',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          SelectableText(downloadDirectory),
        ],
      ),
    );
  }
}
