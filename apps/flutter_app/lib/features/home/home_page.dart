import 'package:material_ui/material_ui.dart';

import '../../core/services/download_service.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.downloadService});

  final DownloadService downloadService;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _formKey = GlobalKey<FormState>();
  final _controller = TextEditingController();
  final _fileNameController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _controller.dispose();
    _fileNameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting || !_formKey.currentState!.validate()) return;
    setState(() => _isSubmitting = true);
    try {
      await widget.downloadService.enqueueUrl(
        _controller.text.trim(),
        fileName: _fileNameController.text.trim().isEmpty
            ? null
            : _fileNameController.text.trim(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Download started.')));
      _controller.clear();
      _fileNameController.clear();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start download: $error')),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Add Download', style: TextStyle(fontSize: 20)),
            const SizedBox(height: 12),
            TextFormField(
              controller: _controller,
              decoration: const InputDecoration(
                labelText: 'URL',
                hintText: 'https://example.com/file.mp4',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                final text = value?.trim() ?? '';
                final uri = Uri.tryParse(text);
                if (uri == null ||
                    !uri.hasAuthority ||
                    uri.host.isEmpty ||
                    uri.userInfo.isNotEmpty ||
                    !(uri.scheme == 'http' || uri.scheme == 'https')) {
                  return 'Enter an HTTP or HTTPS URL without credentials.';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _fileNameController,
              decoration: const InputDecoration(
                labelText: 'File name (optional)',
                hintText: 'Uses the server file name when empty',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _isSubmitting ? null : _submit,
              icon: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download),
              label: Text(_isSubmitting ? 'Adding...' : 'Download'),
            ),
            const SizedBox(height: 24),
            const Text(
              'Downloads are saved locally. No telemetry is collected.',
            ),
          ],
        ),
      ),
    );
  }
}
