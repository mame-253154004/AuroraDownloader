import 'dart:async';
import 'dart:io';

import 'package:aurora_downloader_app/core/services/download_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileDownloadService', () {
    late Directory directory;
    late HttpServer server;
    late FileDownloadService service;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'aurora-download-test-',
      );
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      service = FileDownloadService(
        directory: directory,
        allowLocalNetworkForTesting: true,
      );
      await service.initialize();
    });

    tearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });

    test(
      'downloads a file, uses its response name, and restores history',
      () async {
        server.listen((request) async {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = 11
            ..headers.set(
              HttpHeaders.contentDispositionHeader,
              'attachment; filename="server-name.bin"',
            );
          request.response.add('hello world'.codeUnits);
          await request.response.close();
        });

        final completion = service
            .watchDownloads()
            .firstWhere(
              (items) =>
                  items.any((item) => item.status == DownloadStatus.completed),
            )
            .timeout(const Duration(seconds: 5));
        final id = await service.enqueueUrl(
          'http://127.0.0.1:${server.port}/requested-name.bin',
          fileName: 'requested-name.bin',
        );
        final completed = (await completion).single;

        expect(completed.id, id);
        expect(completed.fileName, 'server-name.bin');
        expect(completed.downloadedBytes, 11);
        expect(
          await File(completed.destinationPath!).readAsString(),
          'hello world',
        );

        await service.dispose();
        service = FileDownloadService(
          directory: directory,
          allowLocalNetworkForTesting: true,
        );
        await service.initialize();

        final restored = (await service.watchDownloads().first).single;
        expect(restored.id, id);
        expect(restored.status, DownloadStatus.completed);
        expect(restored.destinationPath, completed.destinationPath);
      },
    );

    test('rejects credentials and local network targets by default', () async {
      final productionService = FileDownloadService(directory: directory);
      await productionService.initialize();
      addTearDown(productionService.dispose);

      await expectLater(
        productionService.enqueueUrl('https://user:password@example.com/file'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        productionService.enqueueUrl('http://127.0.0.1:${server.port}/file'),
        throwsA(isA<FormatException>()),
      );
      expect(await productionService.watchDownloads().first, isEmpty);
    });

    test('cancels a running download and removes its partial file', () async {
      final responseStarted = Completer<void>();
      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = 1024 * 1024;
        await request.response.flush();
        responseStarted.complete();
        try {
          for (var index = 0; index < 64; index++) {
            request.response.add(List<int>.filled(1024, 120));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await request.response.close();
        } on SocketException {
          // The client closes the connection when cancellation stops the stream.
        }
      });

      final id = await service.enqueueUrl(
        'http://127.0.0.1:${server.port}/slow.bin',
      );
      await responseStarted.future.timeout(const Duration(seconds: 5));
      await service.cancel(id);

      final cancelled = await service
          .watchDownloads()
          .firstWhere(
            (items) => items.single.status == DownloadStatus.cancelled,
          )
          .timeout(const Duration(seconds: 5));
      expect(cancelled.single.downloadedBytes, lessThan(1024 * 1024));
      expect(
        directory.listSync().where((entity) => entity.path.endsWith('.part')),
        isEmpty,
      );
    });

    test('marks HTTP failures and reports the error', () async {
      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.notFound
          ..headers.contentLength = 0;
        await request.response.close();
      });
      final error = service.watchErrors().first.timeout(
        const Duration(seconds: 5),
      );

      await service.enqueueUrl('http://127.0.0.1:${server.port}/missing.bin');
      expect(await error, contains('HTTP 404'));
      final item = (await service.watchDownloads().firstWhere(
        (items) => items.single.status == DownloadStatus.failed,
      )).single;
      expect(item.error, contains('HTTP 404'));
    });

    test('rejects unsafe redirect schemes', () async {
      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, 'file:///etc/passwd')
          ..headers.contentLength = 0;
        await request.response.close();
      });

      final error = service.watchErrors().first.timeout(
        const Duration(seconds: 5),
      );
      await service.enqueueUrl('http://127.0.0.1:${server.port}/redirect');

      expect(await error, contains('HTTP or HTTPS'));
      final item = (await service.watchDownloads().firstWhere(
        (items) => items.single.status == DownloadStatus.failed,
      )).single;
      expect(item.status, DownloadStatus.failed);
    });

    test('sanitizes filenames and never overwrites an existing file', () async {
      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = 4;
        request.response.add('data'.codeUnits);
        await request.response.close();
      });
      await File('${directory.path}/_escape.bin').writeAsString('existing');

      final completion = service
          .watchDownloads()
          .firstWhere(
            (items) =>
                items.any((item) => item.status == DownloadStatus.completed),
          )
          .timeout(const Duration(seconds: 5));
      await service.enqueueUrl(
        'http://127.0.0.1:${server.port}/ignored',
        fileName: '../escape.bin',
      );
      final item = (await completion).single;

      expect(item.fileName, '_escape (1).bin');
      expect(await File(item.destinationPath!).readAsString(), 'data');
      expect(
        await File('${directory.path}/_escape.bin').readAsString(),
        'existing',
      );
    });
  });
}
