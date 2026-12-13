import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

enum DownloadStatus { queued, running, completed, failed, cancelled }

typedef HostResolverForTesting = Future<List<InternetAddress>> Function(
  String host,
);

String _requiredString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('Saved download history field "$key" is invalid.');
  }
  return value;
}

int _requiredInt(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! int || value < 0) {
    throw FormatException('Saved download history field "$key" is invalid.');
  }
  return value;
}

class DownloadItem {
  const DownloadItem({
    required this.id,
    required this.url,
    required this.fileName,
    required this.status,
    required this.createdAt,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.destinationPath,
    required this.error,
  });

  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    final id = _requiredString(json, 'id');
    if (!RegExp(r'^[0-9]+-[a-f0-9]{1,8}$').hasMatch(id)) {
      throw const FormatException(
        'Saved download history contains an invalid id.',
      );
    }
    final statusName = json['status'] as String?;
    final status = DownloadStatus.values.where(
      (value) => value.name == statusName,
    );
    if (status.isEmpty) {
      throw const FormatException('Unknown download status in saved history.');
    }

    return DownloadItem(
      id: id,
      url: _requiredString(json, 'url'),
      fileName: _requiredString(json, 'fileName'),
      status: status.first,
      createdAt: DateTime.parse(_requiredString(json, 'createdAt')),
      downloadedBytes: _requiredInt(json, 'downloadedBytes'),
      totalBytes: json['totalBytes'] as int?,
      destinationPath: json['destinationPath'] as String?,
      error: json['error'] as String?,
    );
  }

  final String id;
  final String url;
  final String fileName;
  final DownloadStatus status;
  final DateTime createdAt;
  final int downloadedBytes;
  final int? totalBytes;
  final String? destinationPath;
  final String? error;

  DownloadItem copyWith({
    String? fileName,
    DownloadStatus? status,
    int? downloadedBytes,
    int? totalBytes,
    bool clearTotalBytes = false,
    String? destinationPath,
    bool clearDestinationPath = false,
    String? error,
    bool clearError = false,
  }) {
    return DownloadItem(
      id: id,
      url: url,
      fileName: fileName ?? this.fileName,
      status: status ?? this.status,
      createdAt: createdAt,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      totalBytes: clearTotalBytes ? null : totalBytes ?? this.totalBytes,
      destinationPath: clearDestinationPath
          ? null
          : destinationPath ?? this.destinationPath,
      error: clearError ? null : error ?? this.error,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'url': url,
    'fileName': fileName,
    'status': status.name,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'destinationPath': destinationPath,
    'error': error,
  };
}

abstract class DownloadService {
  String get downloadDirectory;
  Future<void> initialize();
  Future<String> enqueueUrl(String url, {String? fileName});
  Future<void> cancel(String id);
  Stream<List<DownloadItem>> watchDownloads();
  Stream<String> watchErrors();
  Future<void> dispose();
}

class FileDownloadService implements DownloadService {
  factory FileDownloadService({
    required Directory directory,
    int maxDownloadBytes = defaultMaxDownloadBytes,
  }) {
    return FileDownloadService._(
      directory: directory,
      httpClient: HttpClient(),
      maxDownloadBytes: maxDownloadBytes,
      allowLocalNetwork: false,
      resolveHost: InternetAddress.lookup,
    );
  }

  @visibleForTesting
  factory FileDownloadService.forTesting({
    required Directory directory,
    HttpClient? httpClient,
    int maxDownloadBytes = defaultMaxDownloadBytes,
    bool allowLocalNetwork = false,
    HostResolverForTesting? resolveHost,
  }) {
    return FileDownloadService._(
      directory: directory,
      httpClient: httpClient ?? HttpClient(),
      maxDownloadBytes: maxDownloadBytes,
      allowLocalNetwork: allowLocalNetwork,
      resolveHost: resolveHost ?? InternetAddress.lookup,
    );
  }

  FileDownloadService._({
    required Directory directory,
    required HttpClient httpClient,
    required this.maxDownloadBytes,
    required bool allowLocalNetwork,
    required HostResolverForTesting resolveHost,
  }) : _httpClient = httpClient,
       _resolveHost = resolveHost,
       _allowLocalNetwork = allowLocalNetwork {
    if (maxDownloadBytes <= 0) {
      throw ArgumentError.value(
        maxDownloadBytes,
        'maxDownloadBytes',
        'Must be greater than zero.',
      );
    }
    _directory = Directory(directory.absolute.path);
    _httpClient
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 2;
    _httpClient.findProxy = (_) => 'DIRECT';
    _httpClient.connectionFactory = _connectToValidatedAddress;
  }

  static const defaultMaxDownloadBytes = 2 * 1024 * 1024 * 1024;
  static const _historyVersion = 1;
  static const _maxRedirects = 5;
  static const _historyFileName = 'downloads.json';
  static const _progressSaveInterval = Duration(milliseconds: 400);

  late final Directory _directory;
  final HttpClient _httpClient;
  final HostResolverForTesting _resolveHost;
  final int maxDownloadBytes;
  final bool _allowLocalNetwork;
  final Map<String, InternetAddress> _validatedAddresses = {};
  final Map<String, DownloadItem> _items = {};
  final Map<String, Completer<void>> _cancellations = {};
  final StreamController<List<DownloadItem>> _updates =
      StreamController<List<DownloadItem>>.broadcast();
  final StreamController<String> _errors = StreamController<String>.broadcast();
  Future<void> _saveQueue = Future<void>.value();
  bool _initialized = false;
  bool _disposed = false;
  bool _processingQueue = false;

  @override
  String get downloadDirectory => _directory.path;

  File get _historyFile => File(p.join(_directory.path, _historyFileName));

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    await _directory.create(recursive: true);

    if (await _historyFile.exists()) {
      final decoded = jsonDecode(await _historyFile.readAsString());
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != _historyVersion ||
          decoded['downloads'] is! List) {
        throw const FormatException(
          'Saved download history has an invalid format.',
        );
      }

      for (final entry in decoded['downloads'] as List<dynamic>) {
        if (entry is! Map<String, dynamic>) {
          throw const FormatException(
            'Saved download history contains an invalid entry.',
          );
        }
        final item = DownloadItem.fromJson(entry);
        final destinationPath = item.destinationPath;
        if (destinationPath != null &&
            !_isInDownloadDirectory(destinationPath)) {
          throw const FormatException(
            'Saved download history contains a path outside the download folder.',
          );
        }
        _items[item.id] = item;
      }
    }

    _initialized = true;
    for (final item in _items.values.toList()) {
      if (item.status == DownloadStatus.running) {
        final partial = File(p.join(_directory.path, '.${item.id}.part'));
        if (await partial.exists()) await partial.delete();
        _items[item.id] = item.copyWith(
          status: DownloadStatus.failed,
          error: 'The app closed before this download finished.',
        );
      }
    }
    _publish();
    if (_items.values.any((item) => item.status == DownloadStatus.failed)) {
      await _persist();
    }
    unawaited(_processQueue());
  }

  @override
  Future<String> enqueueUrl(String rawUrl, {String? fileName}) async {
    _ensureInitialized();
    final uri = _parseAndValidateUrl(
      rawUrl,
      allowLocalNetwork: _allowLocalNetwork,
    );
    final id = _newId();
    final item = DownloadItem(
      id: id,
      url: uri.toString(),
      fileName: _sanitizeFileName(fileName ?? _fileNameFromUri(uri)),
      status: DownloadStatus.queued,
      createdAt: DateTime.now().toUtc(),
      downloadedBytes: 0,
      totalBytes: null,
      destinationPath: null,
      error: null,
    );
    _items[id] = item;
    _publish();
    await _persist();
    unawaited(_processQueue());
    return id;
  }

  @override
  Future<void> cancel(String id) async {
    _ensureInitialized();
    final item = _items[id];
    if (item == null ||
        item.status == DownloadStatus.completed ||
        item.status == DownloadStatus.failed ||
        item.status == DownloadStatus.cancelled) {
      return;
    }

    if (item.status == DownloadStatus.queued) {
      await _setItem(
        item.copyWith(
          status: DownloadStatus.cancelled,
          error: 'Cancelled.',
          clearDestinationPath: true,
        ),
      );
      return;
    }

    final cancellation = _cancellations[id];
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
  }

  @override
  Stream<List<DownloadItem>> watchDownloads() {
    return Stream<List<DownloadItem>>.multi((controller) {
      controller.add(_snapshot());
      final subscription = _updates.stream.listen(
        controller.add,
        onError: controller.addError,
      );
      controller.onCancel = subscription.cancel;
    });
  }

  @override
  Stream<String> watchErrors() => _errors.stream;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final cancellation in _cancellations.values) {
      if (!cancellation.isCompleted) cancellation.complete();
    }
    while (_processingQueue) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await _saveQueue;
    _httpClient.close(force: true);
    await _updates.close();
    await _errors.close();
  }

  Future<void> _processQueue() async {
    if (_processingQueue || _disposed || !_initialized) return;
    _processingQueue = true;
    try {
      while (!_disposed) {
        final queued =
            _items.values
                .where((item) => item.status == DownloadStatus.queued)
                .toList()
              ..sort(
                (left, right) => left.createdAt.compareTo(right.createdAt),
              );
        if (queued.isEmpty) break;
        try {
          await _download(queued.first);
        } catch (error) {
          final item = _items[queued.first.id] ?? queued.first;
          _items[item.id] = item.copyWith(
            status: DownloadStatus.failed,
            error: _errorMessage(error),
            clearDestinationPath: true,
          );
          _publish();
          _errors.add(_errorMessage(error));
          try {
            await _persist();
          } catch (persistenceError) {
            _errors.add(
              'Could not save download status: ${_errorMessage(persistenceError)}',
            );
          }
        }
      }
    } finally {
      _processingQueue = false;
      if (!_disposed &&
          _items.values.any((item) => item.status == DownloadStatus.queued)) {
        unawaited(_processQueue());
      }
    }
  }

  Future<void> _download(DownloadItem original) async {
    final cancellation = Completer<void>();
    _cancellations[original.id] = cancellation;
    File? partialFile;
    RandomAccessFile? output;
    StreamIterator<List<int>>? responseIterator;

    try {
      var item = original.copyWith(
        status: DownloadStatus.running,
        downloadedBytes: 0,
        clearTotalBytes: true,
        clearDestinationPath: true,
        clearError: true,
      );
      await _setItem(item);

      var uri = _parseAndValidateUrl(
        item.url,
        allowLocalNetwork: _allowLocalNetwork,
      );
      var response = await _openResponse(uri, cancellation);
      var redirects = 0;
      while (_isRedirect(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _discardResponse(response);
        if (location == null || redirects >= _maxRedirects) {
          throw const FormatException(
            'The server returned an invalid or excessive redirect.',
          );
        }
        uri = _parseAndValidateUrl(
          uri.resolve(location).toString(),
          allowLocalNetwork: _allowLocalNetwork,
        );
        redirects++;
        response = await _openResponse(uri, cancellation);
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        await _discardResponse(response);
        throw HttpException('The server returned HTTP ${response.statusCode}.');
      }

      final contentLength = response.contentLength;
      if (contentLength > maxDownloadBytes) {
        await _discardResponse(response);
        throw _sizeLimitExceeded();
      }

      final headerFileName = _fileNameFromHeader(
        response.headers.value('content-disposition'),
      );
      var fileName = _sanitizeFileName(
        headerFileName == null || headerFileName.isEmpty
            ? item.fileName
            : headerFileName,
      );
      final target = await _availableTarget(fileName);
      fileName = p.basename(target.path);
      partialFile = File(p.join(_directory.path, '.${item.id}.part'));
      if (await partialFile.exists()) await partialFile.delete();
      output = await partialFile.open(mode: FileMode.writeOnly);

      item = item.copyWith(
        fileName: fileName,
        totalBytes: contentLength < 0 ? null : contentLength,
      );
      await _setItem(item);

      final iterator = responseIterator = StreamIterator<List<int>>(response);
      var lastSavedProgress = DateTime.now();
      while (true) {
        if (cancellation.isCompleted) throw const _DownloadCancelled();
        final hasNext = await Future.any<bool>([
          iterator.moveNext().timeout(
            const Duration(seconds: 60),
            onTimeout: () =>
                throw TimeoutException('Download stalled for 60 seconds.'),
          ),
          cancellation.future.then((_) => false),
        ]);
        if (!hasNext) {
          if (cancellation.isCompleted) throw const _DownloadCancelled();
          break;
        }

        final chunk = iterator.current;
        final downloadedBytes = item.downloadedBytes + chunk.length;
        if (downloadedBytes > maxDownloadBytes) {
          throw _sizeLimitExceeded();
        }
        await output.writeFrom(chunk);
        item = item.copyWith(downloadedBytes: downloadedBytes);
        _items[item.id] = item;
        _publish();

        if (DateTime.now().difference(lastSavedProgress) >=
            _progressSaveInterval) {
          await _persist();
          lastSavedProgress = DateTime.now();
        }
      }

      if (contentLength >= 0 && item.downloadedBytes != contentLength) {
        throw const HttpException(
          'The server closed the connection before the file finished.',
        );
      }

      await output.flush();
      await output.close();
      output = null;
      final savedFile = await partialFile.rename(target.path);
      partialFile = null;

      final completedItem = item.copyWith(
        status: DownloadStatus.completed,
        destinationPath: savedFile.path,
        clearError: true,
      );
      _items[completedItem.id] = completedItem;
      _publish();
      try {
        await _persist();
      } catch (error) {
        _errors.add(
          'Download completed, but its history could not be saved: '
          '${_errorMessage(error)}',
        );
      }
    } on _DownloadCancelled {
      await _cleanupPartial(responseIterator, output, partialFile);
      output = null;
      final current = _items[original.id] ?? original;
      await _setItem(
        current.copyWith(
          status: DownloadStatus.cancelled,
          error: 'Cancelled.',
          clearDestinationPath: true,
        ),
      );
    } catch (error) {
      await _cleanupPartial(responseIterator, output, partialFile);
      output = null;
      final message = _errorMessage(error);
      final current = _items[original.id] ?? original;
      _items[original.id] = current.copyWith(
        status: DownloadStatus.failed,
        error: message,
        clearDestinationPath: true,
      );
      _publish();
      try {
        await _persist();
      } catch (persistenceError) {
        _errors.add(
          'Download failed ($message), and its status could not be saved: '
          '${_errorMessage(persistenceError)}',
        );
      }
      _errors.add(message);
    } finally {
      try {
        await responseIterator?.cancel();
      } catch (error) {
        _errors.add(
          'Could not close the download response: ${_errorMessage(error)}',
        );
      }
      _cancellations.remove(original.id);
    }
  }

  Future<void> _cleanupPartial(
    StreamIterator<List<int>>? responseIterator,
    RandomAccessFile? output,
    File? partialFile,
  ) async {
    try {
      await responseIterator?.cancel();
    } catch (error) {
      _errors.add(
        'Could not stop the download response: ${_errorMessage(error)}',
      );
    }
    try {
      await output?.close();
    } catch (error) {
      _errors.add(
        'Could not close the partial download: ${_errorMessage(error)}',
      );
    }
    if (partialFile != null) {
      try {
        if (await partialFile.exists()) await partialFile.delete();
      } catch (error) {
        _errors.add(
          'Could not remove the partial download: ${_errorMessage(error)}',
        );
      }
    }
  }

  Future<HttpClientResponse> _openResponse(
    Uri uri,
    Completer<void> cancellation,
  ) async {
    if (cancellation.isCompleted) throw const _DownloadCancelled();
    await _validateResolvedHost(uri, cancellation);
    HttpClientRequest? request;
    try {
      final openingRequest = _httpClient.getUrl(uri);
      late final HttpClientRequest openedRequest;
      try {
        openedRequest = await Future.any<HttpClientRequest>([
          openingRequest.timeout(const Duration(seconds: 30)),
          cancellation.future.then((_) => throw const _DownloadCancelled()),
        ]);
      } catch (_) {
        unawaited(
          openingRequest.then<void>(
            (request) => request.abort(),
            onError: (Object _) {},
          ),
        );
        rethrow;
      }
      request = openedRequest;
      openedRequest.followRedirects = false;
      openedRequest.headers.set(HttpHeaders.acceptHeader, '*/*');
      openedRequest.headers.set(
        HttpHeaders.userAgentHeader,
        'AuroraDownloader/0.1',
      );
      if (cancellation.isCompleted) throw const _DownloadCancelled();
      return await Future.any<HttpClientResponse>([
        openedRequest.close().timeout(const Duration(seconds: 30)),
        cancellation.future.then((_) => throw const _DownloadCancelled()),
      ]);
    } catch (_) {
      request?.abort();
      rethrow;
    } finally {
      _validatedAddresses.remove(_hostKey(uri));
    }
  }

  Future<void> _validateResolvedHost(
    Uri uri,
    Completer<void> cancellation,
  ) async {
    final addresses = await Future.any<List<InternetAddress>>([
      _resolveHost(uri.host).timeout(const Duration(seconds: 10)),
      cancellation.future.then((_) => throw const _DownloadCancelled()),
    ]);
    if (addresses.isEmpty ||
        (!_allowLocalNetwork && addresses.any(_isBlockedAddress))) {
      throw const FormatException(
        'The URL resolves to a blocked local or reserved address.',
      );
    }
    _validatedAddresses[_hostKey(uri)] = addresses.first;
  }

  Future<ConnectionTask<Socket>> _connectToValidatedAddress(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (proxyHost != null || proxyPort != null) {
      throw const HttpException(
        'Proxy connections are not supported for validated downloads.',
      );
    }
    final address = _validatedAddresses[_hostKey(uri)];
    if (address == null) {
      throw StateError('Resolve and validate the host before connecting.');
    }
    final connection = await Socket.startConnect(address, uri.port);
    if (uri.scheme != 'https') return connection;

    Socket? socket;
    var cancelled = false;
    final Future<Socket> secureSocket = connection.socket.then((
      connectedSocket,
    ) {
      socket = connectedSocket;
      if (cancelled) {
        connectedSocket.destroy();
        throw const SocketException('Connection attempt was cancelled.');
      }
      return SecureSocket.secure(connectedSocket, host: uri.host);
    });
    return ConnectionTask.fromSocket(secureSocket, () {
      cancelled = true;
      connection.cancel();
      socket?.destroy();
    });
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    await response
        .listen(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {
            _errors.add(
              'Could not discard an HTTP response body: '
              '${_errorMessage(error)}',
            );
          },
        )
        .cancel();
  }

  static Uri _parseAndValidateUrl(
    String rawUrl, {
    bool allowLocalNetwork = false,
  }) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException(
        'Enter a valid HTTP or HTTPS URL without credentials.',
      );
    }
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (!allowLocalNetwork &&
        (host == 'localhost' ||
            host.endsWith('.localhost') ||
            host.endsWith('.local'))) {
      throw const FormatException('Local network URLs are blocked by default.');
    }
    final address = InternetAddress.tryParse(uri.host);
    if (!allowLocalNetwork && address != null && _isBlockedAddress(address)) {
      throw const FormatException(
        'Local and reserved IP addresses are blocked.',
      );
    }
    return uri;
  }

  static String _hostKey(Uri uri) => '${uri.host.toLowerCase()}|${uri.port}';

  static bool _isBlockedAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final first = bytes[0];
      final second = bytes[1];
      return first == 0 ||
          first == 10 ||
          first == 127 ||
          (first == 169 && second == 254) ||
          (first == 172 && second >= 16 && second <= 31) ||
          (first == 100 && second >= 64 && second <= 127) ||
          (first == 192 && (second == 0 || second == 168)) ||
          (first == 192 && second == 88 && bytes[2] == 99) ||
          (first == 198 && (second == 18 || second == 19)) ||
          (first == 198 && second == 51 && bytes[2] == 100) ||
          (first == 203 && second == 0 && bytes[2] == 113) ||
          first >= 224;
    }

    final isIpv4Mapped =
        bytes.take(10).every((byte) => byte == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    final isIpv4Compatible = bytes.take(12).every((byte) => byte == 0);
    final isGlobalUnicast = (bytes[0] & 0xe0) == 0x20;
    if (isIpv4Mapped ||
        isIpv4Compatible ||
        !isGlobalUnicast ||
        (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) ||
        (bytes[0] == 0x20 && bytes[1] == 0x02)) {
      return true;
    }

    return bytes[0] == 0x20 &&
        bytes[1] == 0x01 &&
        bytes[2] == 0x0d &&
        bytes[3] == 0xb8;
  }

  HttpException _sizeLimitExceeded() => HttpException(
    'The file exceeds the configured maximum of $maxDownloadBytes bytes.',
  );

  bool _isInDownloadDirectory(String path) {
    final absolutePath = p.normalize(p.absolute(path));
    final directoryPath = p.normalize(p.absolute(_directory.path));
    return p.isWithin(directoryPath, absolutePath);
  }

  Future<File> _availableTarget(String fileName) async {
    var stem = fileName;
    var extension = '';
    final dot = fileName.lastIndexOf('.');
    if (dot > 0) {
      stem = fileName.substring(0, dot);
      extension = fileName.substring(dot);
    }
    for (var index = 0; index < 10000; index++) {
      final suffix = index == 0 ? '' : ' ($index)';
      final path = p.join(_directory.path, '$stem$suffix$extension');
      if (!await File(path).exists()) return File(path);
    }
    throw const FileSystemException(
      'Could not reserve a unique download filename.',
    );
  }

  Future<void> _setItem(DownloadItem item) async {
    _items[item.id] = item;
    _publish();
    await _persist();
  }

  Future<void> _persist() {
    final snapshot = jsonEncode({
      'version': _historyVersion,
      'downloads': _snapshot().map((item) => item.toJson()).toList(),
    });
    final save = _saveQueue.then<void>((_) {}, onError: (Object _) {}).then((
      _,
    ) async {
      final temporary = File(p.join(_directory.path, '$_historyFileName.tmp'));
      await temporary.writeAsString(snapshot, flush: true);
      await temporary.rename(_historyFile.path);
    });
    _saveQueue = save;
    return save;
  }

  void _publish() {
    if (!_updates.isClosed) _updates.add(_snapshot());
  }

  List<DownloadItem> _snapshot() {
    final items = _items.values.toList()
      ..sort((left, right) => right.createdAt.compareTo(left.createdAt));
    return List.unmodifiable(items);
  }

  void _ensureInitialized() {
    if (!_initialized) {
      throw StateError('Initialize the download service before using it.');
    }
    if (_disposed) throw StateError('The download service has been disposed.');
  }

  static bool _isRedirect(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  static String _fileNameFromUri(Uri uri) {
    if (uri.pathSegments.isEmpty) return 'download.bin';
    final lastSegment = uri.pathSegments.last;
    if (lastSegment.isEmpty) return 'download.bin';
    return Uri.decodeComponent(lastSegment);
  }

  static String? _fileNameFromHeader(String? header) {
    if (header == null) return null;
    final encoded = RegExp(
      r'''filename\*\s*=\s*(?:UTF-8'')?([^;]+)''',
      caseSensitive: false,
    ).firstMatch(header);
    if (encoded != null) {
      final value = encoded.group(1)!.trim().replaceAll('"', '');
      try {
        return Uri.decodeComponent(value);
      } on FormatException {
        return value;
      }
    }
    return RegExp(
          r'''filename\s*=\s*"([^"]+)"''',
          caseSensitive: false,
        ).firstMatch(header)?.group(1) ??
        RegExp(
          r'''filename\s*=\s*([^;]+)''',
          caseSensitive: false,
        ).firstMatch(header)?.group(1)?.trim();
  }

  static String _sanitizeFileName(String requested) {
    var name = requested
        .trim()
        .replaceAll(RegExp(r'[/\\\x00-\x1f<>:"|?*]'), '_')
        .replaceAll(RegExp(r'^\.+'), '')
        .trim();
    if (name.isEmpty) name = 'download.bin';
    if (name.length > 180) {
      final dot = name.lastIndexOf('.');
      final extension = dot > 0 && name.length - dot <= 20
          ? name.substring(dot)
          : '';
      name = '${name.substring(0, 180 - extension.length)}$extension';
    }
    final stem = name.split('.').first.toUpperCase();
    if (RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$').hasMatch(stem)) {
      name = '_$name';
    }
    return name;
  }

  static String _newId() {
    final random = Random.secure();
    return '${DateTime.now().microsecondsSinceEpoch}-'
        '${random.nextInt(1 << 32).toRadixString(16)}';
  }

  static String _errorMessage(Object error) {
    if (error is _DownloadCancelled) return 'Cancelled.';
    if (error is TimeoutException) {
      return error.message ?? 'The request timed out.';
    }
    if (error is SocketException) return error.message;
    if (error is HttpException) return error.message;
    if (error is FormatException) return error.message;
    if (error is FileSystemException) return error.message;
    return 'Download failed: $error';
  }
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}
