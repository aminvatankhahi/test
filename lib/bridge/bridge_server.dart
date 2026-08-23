import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'bridge_service.dart';
import 'usb_printer.dart';
import 'usb_scanner.dart';

/// Default HTTP/WebSocket port of the bridge.
const int kBridgeHttpPort = 9100;

/// Default raw socket port of the bridge (newline delimited JSON).
const int kBridgeSocketPort = 9101;

/// Exposes [BridgeService] over HTTP, WebSocket and a raw TCP socket.
///
/// Client apps such as MikCafe use one of three transports:
///  * `HTTP` for request/response calls (`GET /api/printers`, `POST /api/print`)
///  * `WebSocket ws://host:9100/ws` for live scan events plus the same commands
///  * `TCP 9101` newline delimited JSON for clients that avoid an HTTP stack
class BridgeServer {
  BridgeServer(
    this.service, {
    this.httpPort = kBridgeHttpPort,
    this.socketPort = kBridgeSocketPort,
    this.address,
  });

  final BridgeService service;
  final int httpPort;
  final int socketPort;

  /// Interface to bind to; defaults to every interface so LAN apps can connect.
  final InternetAddress? address;

  HttpServer? _http;
  ServerSocket? _socket;
  StreamSubscription<ScanEvent>? _scanSubscription;
  final Set<WebSocket> _sockets = <WebSocket>{};
  final Set<Socket> _rawSockets = <Socket>{};

  bool get isRunning => _http != null || _socket != null;

  Future<void> start() async {
    if (isRunning) {
      return;
    }
    final InternetAddress bind = address ?? InternetAddress.anyIPv4;
    _http = await HttpServer.bind(bind, httpPort, shared: true);
    _socket = await ServerSocket.bind(bind, socketPort, shared: true);
    _http!.listen(_handleHttp, onError: (Object _) {});
    _socket!.listen(_handleRawSocket, onError: (Object _) {});
    _scanSubscription = service.scans.listen(_broadcastScan);
  }

  Future<void> stop() async {
    await _scanSubscription?.cancel();
    _scanSubscription = null;
    for (final WebSocket socket in _sockets.toList()) {
      await socket.close();
    }
    _sockets.clear();
    for (final Socket socket in _rawSockets.toList()) {
      socket.destroy();
    }
    _rawSockets.clear();
    await _http?.close(force: true);
    await _socket?.close();
    _http = null;
    _socket = null;
  }

  Future<void> _handleHttp(HttpRequest request) async {
    request.response.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Headers', 'Content-Type')
      ..set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');

    if (request.method == 'OPTIONS') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }

    final String path = request.uri.path;
    if (path == '/ws') {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        await _writeJson(request, HttpStatus.badRequest,
            <String, dynamic>{'ok': false, 'error': 'expected websocket upgrade'});
        return;
      }
      final WebSocket socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      socket.add(jsonEncode(<String, dynamic>{
        'event': 'status',
        ...service.status(),
      }));
      socket.listen(
        (Object? message) async {
          final Map<String, dynamic> response =
              await _handleCommand(_decodeCommand(message));
          socket.add(jsonEncode(response));
        },
        onDone: () => _sockets.remove(socket),
        onError: (Object _) => _sockets.remove(socket),
      );
      return;
    }

    try {
      switch ('${request.method} $path') {
        case 'GET /api/health':
          await _writeJson(request, HttpStatus.ok, service.status());
          return;
        case 'GET /api/printers':
          final bool usbOnly = request.uri.queryParameters['usbOnly'] == 'true';
          final bool refresh = request.uri.queryParameters['refresh'] != 'false';
          final List<BridgePrinter> printers = refresh
              ? await service.refreshPrinters(usbOnly: usbOnly)
              : service.printers;
          await _writeJson(request, HttpStatus.ok, <String, dynamic>{
            'ok': true,
            'printers': printers
                .where((BridgePrinter p) => !usbOnly || p.isUsb)
                .map((BridgePrinter p) => p.toJson())
                .toList(),
          });
          return;
        case 'POST /api/print':
          final Map<String, dynamic> body = await _readJson(request);
          final int written = await service.print(PrintJob.fromJson(body));
          await _writeJson(request, HttpStatus.ok,
              <String, dynamic>{'ok': true, 'bytes': written});
          return;
        case 'POST /api/print/test':
          final Map<String, dynamic> body = await _readJson(request);
          final String printer =
              body['printer'] as String? ?? service.defaultPrinter ?? '';
          final int written = await service.printTestPage(printer);
          await _writeJson(request, HttpStatus.ok,
              <String, dynamic>{'ok': true, 'bytes': written});
          return;
        case 'GET /api/scan/last':
          await _writeJson(request, HttpStatus.ok, <String, dynamic>{
            'ok': true,
            'scan': service.lastScan?.toJson(),
          });
          return;
        case 'POST /api/scan/simulate':
          final Map<String, dynamic> body = await _readJson(request);
          service.simulateScan(body['code'] as String? ?? '');
          await _writeJson(request, HttpStatus.ok, <String, dynamic>{'ok': true});
          return;
        default:
          await _writeJson(request, HttpStatus.notFound,
              <String, dynamic>{'ok': false, 'error': 'unknown endpoint'});
          return;
      }
    } catch (error) {
      await _writeJson(request, HttpStatus.badRequest,
          <String, dynamic>{'ok': false, 'error': '$error'});
    }
  }

  void _handleRawSocket(Socket socket) {
    _rawSockets.add(socket);
    socket.write('${jsonEncode(<String, dynamic>{
          'event': 'status',
          ...service.status(),
        })}\n');
    socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (String line) async {
            if (line.trim().isEmpty) {
              return;
            }
            final Map<String, dynamic> response =
                await _handleCommand(_decodeCommand(line));
            socket.write('${jsonEncode(response)}\n');
          },
          onDone: () => _rawSockets.remove(socket),
          onError: (Object _) {
            _rawSockets.remove(socket);
            socket.destroy();
          },
          cancelOnError: true,
        );
  }

  /// Runs one command shared by the WebSocket and TCP transports.
  Future<Map<String, dynamic>> _handleCommand(Map<String, dynamic> command) async {
    final Object? id = command['id'];
    try {
      switch (command['action']) {
        case 'status':
          return <String, dynamic>{'id': id, ...service.status()};
        case 'printers':
          final bool usbOnly = command['usbOnly'] == true;
          final List<BridgePrinter> printers =
              await service.refreshPrinters(usbOnly: usbOnly);
          return <String, dynamic>{
            'id': id,
            'ok': true,
            'printers': printers
                .where((BridgePrinter p) => !usbOnly || p.isUsb)
                .map((BridgePrinter p) => p.toJson())
                .toList(),
          };
        case 'print':
          final int written = await service.print(PrintJob.fromJson(command));
          return <String, dynamic>{'id': id, 'ok': true, 'bytes': written};
        case 'printTest':
          final String printer =
              command['printer'] as String? ?? service.defaultPrinter ?? '';
          final int written = await service.printTestPage(printer);
          return <String, dynamic>{'id': id, 'ok': true, 'bytes': written};
        case 'lastScan':
          return <String, dynamic>{
            'id': id,
            'ok': true,
            'scan': service.lastScan?.toJson(),
          };
        case 'simulateScan':
          service.simulateScan(command['code'] as String? ?? '');
          return <String, dynamic>{'id': id, 'ok': true};
        default:
          return <String, dynamic>{
            'id': id,
            'ok': false,
            'error': 'unknown action "${command['action']}"',
          };
      }
    } catch (error) {
      return <String, dynamic>{'id': id, 'ok': false, 'error': '$error'};
    }
  }

  void _broadcastScan(ScanEvent scan) {
    final String payload =
        jsonEncode(<String, dynamic>{'event': 'scan', ...scan.toJson()});
    for (final WebSocket socket in _sockets) {
      socket.add(payload);
    }
    for (final Socket socket in _rawSockets) {
      socket.write('$payload\n');
    }
  }

  Map<String, dynamic> _decodeCommand(Object? message) {
    try {
      final Object? decoded = jsonDecode(message is String ? message : '$message');
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return <String, dynamic>{'action': '$decoded'};
    } on FormatException {
      return <String, dynamic>{'action': 'invalid'};
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final String body = await utf8.decoder.bind(request).join();
    if (body.trim().isEmpty) {
      return <String, dynamic>{};
    }
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('expected a JSON object body');
    }
    return decoded;
  }

  Future<void> _writeJson(
    HttpRequest request,
    int status,
    Map<String, dynamic> body,
  ) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }
}
