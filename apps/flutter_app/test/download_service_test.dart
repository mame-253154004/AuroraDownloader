import 'package:aurora_downloader_app/core/services/download_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MockDownloadService', () {
    test('publishes an item when a URL is enqueued', () async {
      final service = MockDownloadService();
      final update = expectLater(
        service.watchDownloads(),
        emits(
          isA<List<DownloadItem>>().having(
            (items) => items.single.status,
            'status',
            'queued (placeholder)',
          ),
        ),
      );

      await service.enqueueUrl('https://example.com/file.bin');
      await update;
    });

    test('publishes the cancelled status for an item', () async {
      final service = MockDownloadService();
      final id = await service.enqueueUrl('https://example.com/file.bin');
      final update = expectLater(
        service.watchDownloads(),
        emits(
          isA<List<DownloadItem>>().having(
            (items) => items.single.status,
            'status',
            'cancelled',
          ),
        ),
      );

      await service.cancel(id);
      await update;
    });
  });
}
