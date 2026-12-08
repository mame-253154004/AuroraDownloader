import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/services/download_service.dart';

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key, required this.downloadService});

  final DownloadService downloadService;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<DownloadItem>>(
      stream: downloadService.watchDownloads(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text('Could not load downloads: ${snapshot.error}'),
          );
        }
        final items = snapshot.data ?? const [];
        if (items.isEmpty) {
          return const Center(
            child: Text('No downloads yet. Add a URL to get started.'),
          );
        }

        return ListView.separated(
          padding: const EdgeInsets.all(12),
          itemCount: items.length,
          separatorBuilder: (context, index) => const SizedBox(height: 8),
          itemBuilder: (context, index) => _DownloadTile(
            item: items[index],
            downloadService: downloadService,
          ),
        );
      },
    );
  }
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({required this.item, required this.downloadService});

  final DownloadItem item;
  final DownloadService downloadService;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canCancel =
        item.status == DownloadStatus.queued ||
        item.status == DownloadStatus.running;
    final progress = item.totalBytes == null || item.totalBytes == 0
        ? null
        : (item.downloadedBytes / item.totalBytes!).clamp(0.0, 1.0);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (item.status == DownloadStatus.completed &&
                    item.destinationPath != null)
                  IconButton(
                    tooltip: 'Share downloaded file',
                    onPressed: () => _shareFile(context),
                    icon: const Icon(Icons.share),
                  ),
                if (canCancel)
                  IconButton(
                    tooltip: 'Cancel download',
                    onPressed: () => downloadService.cancel(item.id),
                    icon: const Icon(Icons.cancel_outlined),
                  ),
              ],
            ),
            Text(
              item.url,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (item.status == DownloadStatus.running)
              LinearProgressIndicator(value: progress),
            const SizedBox(height: 6),
            Text(
              _statusText(item),
              style: TextStyle(
                color: item.status == DownloadStatus.failed
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (item.destinationPath != null)
              Text(
                item.destinationPath!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            if (item.error != null &&
                item.status != DownloadStatus.failed &&
                item.status != DownloadStatus.cancelled)
              Text(
                item.error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }

  String _statusText(DownloadItem item) {
    switch (item.status) {
      case DownloadStatus.queued:
        return 'Queued';
      case DownloadStatus.running:
        final total = item.totalBytes == null
            ? ''
            : ' of ${_formatBytes(item.totalBytes!)}';
        return 'Downloading ${_formatBytes(item.downloadedBytes)}$total';
      case DownloadStatus.completed:
        return 'Completed - ${_formatBytes(item.downloadedBytes)}';
      case DownloadStatus.failed:
        return 'Failed: ${item.error ?? 'Unknown error'}';
      case DownloadStatus.cancelled:
        return 'Cancelled';
    }
  }

  Future<void> _shareFile(BuildContext context) async {
    final path = item.destinationPath;
    if (path == null || !await File(path).exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('The downloaded file is no longer available.'),
          ),
        );
      }
      return;
    }

    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path)], title: item.fileName),
      );
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not share file: $error')));
      }
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
