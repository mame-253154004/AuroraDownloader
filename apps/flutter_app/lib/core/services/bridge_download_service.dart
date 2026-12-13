import 'dart:async';

import 'download_service.dart';
import 'rust_bridge_contract.dart';

class BridgeDownloadService implements DownloadService {
  BridgeDownloadService(this._bridgeApi);

  final RustBridgeApi _bridgeApi;
  final StreamController<List<DownloadItem>> _controller =
      StreamController<List<DownloadItem>>.broadcast();

  bool _initialized = false;
  List<DownloadItem> _items = const [];

  @override
  String get downloadDirectory => 'Configured by the Rust download backend';

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      await refresh();
    } catch (_) {
      _initialized = false;
      rethrow;
    }
  }

  Future<void> refresh() async {
    final list = await _bridgeApi.listDownloads();
    _items = list.map(_fromSummary).toList(growable: false);
    if (!_controller.isClosed) _controller.add(_items);
  }

  @override
  Future<String> enqueueUrl(String url, {String? fileName}) async {
    final id = await _bridgeApi.createDownload(
      BridgeDownloadRequest(
        url: url,
        destinationDir: '.',
        fileName: fileName ?? _fileNameFromUrl(url),
      ),
    );
    await refresh();
    return id;
  }

  @override
  Future<void> cancel(String id) async {
    await _bridgeApi.cancelDownload(id);
    await refresh();
  }

  @override
  Stream<List<DownloadItem>> watchDownloads() {
    if (!_initialized) {
      unawaited(initialize());
    }
    return Stream<List<DownloadItem>>.multi((controller) {
      controller.add(_items);
      final subscription = _controller.stream.listen(
        controller.add,
        onError: controller.addError,
      );
      controller.onCancel = subscription.cancel;
    });
  }

  @override
  Stream<String> watchErrors() => const Stream<String>.empty();

  @override
  Future<void> dispose() => _controller.close();

  static DownloadItem _fromSummary(BridgeDownloadSummary summary) {
    final normalizedStatus = summary.status.toLowerCase();
    final status = DownloadStatus.values.firstWhere(
      (value) => normalizedStatus.contains(value.name),
      orElse: () => DownloadStatus.queued,
    );
    return DownloadItem(
      id: summary.id,
      url: summary.url,
      fileName: _fileNameFromUrl(summary.url),
      status: status,
      createdAt: DateTime.now().toUtc(),
      downloadedBytes: 0,
      totalBytes: null,
      destinationPath: null,
      error: null,
    );
  }

  static String _fileNameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.pathSegments.isEmpty) return 'download.bin';
    final name = uri.pathSegments.last;
    return name.isEmpty ? 'download.bin' : Uri.decodeComponent(name);
  }
}
