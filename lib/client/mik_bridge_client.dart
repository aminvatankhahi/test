import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A printer as reported by the bridge.
class BridgePrinterInfo {
  const BridgePrinterInfo({
    required this.name,
    required this.port,
    required this.transport,
    required this.isOnline,
    required this.isDefault,
  });

  factory BridgePrinterInfo.fromJson(Map<String, dynamic> json) =>
      BridgePrinterInfo(
        name: json['name'] as String,
        port: json['port'] as String? ?? '',
        transport: json['transport'] as String? ?? 'other',
        isOnline: json['online'] == true,
        isDefault: json['default'] == true,
      );

  final String name;
  final String port;
  final String transport;
  final bool isOnline;
  final bool isDefault;

  bool get isUsb => transport == 'usb';
}

/// A barcode pushed by the bridge.
class BridgeScan {
  const BridgeScan({required this.code, required this.source, required this.at});

  factory BridgeScan.fromJson(Map<String, dynamic> json) => BridgeScan(
        code: json['code'] as String,
        source: json['source'] as String? ?? 'usbHid',
        at: DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime.now(),
      );

  final String code;
  final String source;
  final DateTime at;
}

/// Client for the MikBridge USB printer and scanner bridge.
///
/// Drop this file into an app such as MikCafe. It only uses `dart:io`, so no
/// extra package is needed on Android, iOS, Windows, macOS and Linux (web is not
/// supported because it needs raw sockets).
///
/// ```dart
/// final bridge = MikBridgeClient(host: '192.168.1.20');
/// final printers = await bridge.printers(usbOnly: true);
/// await bridge.printReceipt(printer: printers.first.name, receipt: {
///   'title': 'MIK CAFE',
///   'lines': [
///     {'label': 'Espresso x2', 'value': '120,000'},
///     {'label': 'Total', 'value': '120,000', 'bold': true},
///   ],
///   'qr': 'https://mikcafe.example/invoice/1284',
/// });
/// bridge.scans().listen((scan) => print(scan.code));
/// ```
class MikBridgeClient {
  MikBridgeClient({
    this.host = '127.0.0.1',
    this.httpPort = 9100,
    this.timeout = const Duration(seconds: 8),
  });

  final String host;
  final int httpPort;
  final Duration timeout;

  final HttpClient _http = HttpClient();

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.http('$host:$httpPort', path, query);

  /// Returns the bridge status, or throws when the bridge is unreachable.
  Future<Map<String, dynamic>> health() => _get('/api/health');

  Future<List<BridgePrinterInfo>> printers({bool usbOnly = false}) async {
    final Map<String, dynamic> body = await _get(
      '/api/printers',
      <String, String>{'usbOnly': '$usbOnly'},
    );
    return (body['printers'] as List<dynamic>)
        .map((Object? item) =>
            BridgePrinterInfo.fromJson((item as Map).cast<String, dynamic>()))
        .toList();
  }

  /// Prints ESC/POS bytes that the app built itself.
  Future<int> printRaw({
    required String printer,
    required Uint8List data,
    int copies = 1,
  }) async {
    final Map<String, dynamic> body = await _post('/api/print', <String, dynamic>{
      'printer': printer,
      'raw': base64Encode(data),
      'copies': copies,
    });
    return (body['bytes'] as num).toInt();
  }

  /// Prints plain text lines, letting the bridge add the ESC/POS wrapper.
  Future<int> printText({
    required String printer,
    required String text,
    int copies = 1,
  }) async {
    final Map<String, dynamic> body = await _post('/api/print', <String, dynamic>{
      'printer': printer,
      'text': text,
      'copies': copies,
    });
    return (body['bytes'] as num).toInt();
  }

  /// Prints a structured receipt; see the bridge API docs for the schema.
  Future<int> printReceipt({
    required String printer,
    required Map<String, dynamic> receipt,
    int copies = 1,
  }) async {
    final Map<String, dynamic> body = await _post('/api/print', <String, dynamic>{
      'printer': printer,
      'receipt': receipt,
      'copies': copies,
    });
    return (body['bytes'] as num).toInt();
  }

  Future<int> printTestPage({String printer = 'default'}) async {
    final Map<String, dynamic> body =
        await _post('/api/print/test', <String, dynamic>{'printer': printer});
    return (body['bytes'] as num).toInt();
  }

  /// The most recent barcode, useful right after a screen is opened.
  Future<BridgeScan?> lastScan() async {
    final Map<String, dynamic> body = await _get('/api/scan/last');
    final Object? scan = body['scan'];
    return scan == null
        ? null
        : BridgeScan.fromJson((scan as Map).cast<String, dynamic>());
  }

  /// Live barcodes from the USB scanner attached to the bridge machine.
  ///
  /// The stream reconnects automatically while it has listeners.
  Stream<BridgeScan> scans({
    Duration retryDelay = const Duration(seconds: 3),
  }) {
    late StreamController<BridgeScan> controller;
    WebSocket? socket;
    bool closed = false;

    Future<void> connect() async {
      while (!closed) {
        try {
          socket = await WebSocket.connect('ws://$host:$httpPort/ws');
          await for (final Object? message in socket!) {
            final Object? decoded = jsonDecode('$message');
            if (decoded is Map && decoded['event'] == 'scan') {
              controller.add(BridgeScan.fromJson(decoded.cast<String, dynamic>()));
            }
          }
        } catch (error) {
          controller.addError(error);
        }
        if (closed) {
          return;
        }
        await Future<void>.delayed(retryDelay);
      }
    }

    controller = StreamController<BridgeScan>(
      onListen: connect,
      onCancel: () async {
        closed = true;
        await socket?.close();
      },
    );
    return controller.stream;
  }

  void close() => _http.close(force: true);

  Future<Map<String, dynamic>> _get(String path, [Map<String, String>? query]) async {
    final HttpClientRequest request = await _http.getUrl(_uri(path, query)).timeout(timeout);
    return _readResponse(await request.close().timeout(timeout));
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final HttpClientRequest request = await _http.postUrl(_uri(path)).timeout(timeout);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    return _readResponse(await request.close().timeout(timeout));
  }

  Future<Map<String, dynamic>> _readResponse(HttpClientResponse response) async {
    final String body = await utf8.decoder.bind(response).join();
    final Object? decoded = body.isEmpty ? null : jsonDecode(body);
    if (decoded is! Map<String, dynamic> || decoded['ok'] != true) {
      throw MikBridgeException(
        response.statusCode,
        decoded is Map ? '${decoded['error']}' : body,
      );
    }
    return decoded;
  }
}

/// Raised when the bridge rejects a request.
class MikBridgeException implements Exception {
  const MikBridgeException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'MikBridgeException($statusCode): $message';
}
