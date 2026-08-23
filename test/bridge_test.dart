import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:test/bridge/bridge_server.dart';
import 'package:test/bridge/bridge_service.dart';
import 'package:test/bridge/escpos.dart';
import 'package:test/bridge/usb_scanner.dart';
import 'package:test/client/mik_bridge_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EscPos', () {
    test('starts with the reset and code page commands', () {
      final Uint8List bytes = (EscPos(codePage: 22)..reset()).build();
      expect(bytes.sublist(0, 5), <int>[0x1B, 0x40, 0x1B, 0x74, 22]);
    });

    test('row pads the label and value to the requested width', () {
      final Uint8List bytes = (EscPos()..row('Total', '120000', width: 20)).build();
      expect(latin1.decode(bytes).trimRight(),
          'Total         120000');
    });

    test('cut feeds and emits the partial cut command', () {
      final Uint8List bytes = (EscPos()..cut()).build();
      expect(bytes, <int>[0x0A, 0x0A, 0x0A, 0x1D, 0x56, 0x42, 0x00]);
    });
  });

  group('PrintJob', () {
    test('decodes base64 raw payloads unchanged', () {
      final PrintJob job = PrintJob.fromJson(<String, dynamic>{
        'printer': 'XP-80C',
        'raw': base64Encode(<int>[1, 2, 3]),
        'copies': 2,
      });
      expect(job.printer, 'XP-80C');
      expect(job.payload, <int>[1, 2, 3]);
      expect(job.copies, 2);
    });

    test('builds a receipt with title, rows and a cut', () {
      final PrintJob job = PrintJob.fromJson(<String, dynamic>{
        'printer': 'default',
        'receipt': <String, dynamic>{
          'title': 'MIK CAFE',
          'lines': <dynamic>[
            <String, dynamic>{'label': 'Espresso', 'value': '60000'},
            'thanks',
          ],
        },
      });
      final String text = latin1.decode(job.payload);
      expect(text, contains('MIK CAFE'));
      expect(text, contains('Espresso'));
      expect(text, contains('60000'));
      expect(job.payload.sublist(job.payload.length - 4),
          <int>[0x1D, 0x56, 0x42, 0x00]);
    });

    test('rejects a job without a payload', () {
      expect(
        () => PrintJob.fromJson(<String, dynamic>{'printer': 'XP-80C'}),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('UsbScannerService', () {
    test('publishes injected scans', () async {
      final UsbScannerService scanner = UsbScannerService();
      final Future<ScanEvent> next = scanner.scans.first;
      scanner.injectScan('  1234567890 ');
      final ScanEvent event = await next;
      expect(event.code, '1234567890');
      expect(scanner.lastScan?.code, '1234567890');
      await scanner.dispose();
    });
  });

  group('BridgeServer', () {
    late BridgeService service;
    late BridgeServer server;
    late MikBridgeClient client;

    setUp(() async {
      // flutter_test stubs HttpClient; the HTTP transport needs real sockets.
      HttpOverrides.global = null;
      service = BridgeService();
      server = BridgeServer(
        service,
        httpPort: 19100,
        socketPort: 19101,
        address: InternetAddress.loopbackIPv4,
      );
      await server.start();
      client = MikBridgeClient(host: '127.0.0.1', httpPort: 19100);
    });

    tearDown(() async {
      client.close();
      await server.stop();
      await service.dispose();
    });

    test('serves the bridge status over HTTP', () async {
      final Map<String, dynamic> health = await client.health();
      expect(health['service'], 'mik-bridge');
    });

    test('lists printers over HTTP', () async {
      final List<BridgePrinterInfo> printers = await client.printers();
      expect(printers, isA<List<BridgePrinterInfo>>());
    });

    test('pushes scans to websocket clients', () async {
      final Future<BridgeScan> scan = client.scans().first;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      service.simulateScan('CAFE-1284');
      expect((await scan).code, 'CAFE-1284');
    });

    test('answers commands on the raw socket', () async {
      final Socket socket = await Socket.connect('127.0.0.1', 19101);
      final Stream<String> lines = socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final Future<List<String>> received = lines.take(2).toList();
      socket.write('${jsonEncode(<String, dynamic>{
            'id': 7,
            'action': 'status',
          })}\n');
      final List<String> messages = await received;
      final Map<String, dynamic> response =
          jsonDecode(messages.last) as Map<String, dynamic>;
      expect(response['id'], 7);
      expect(response['ok'], isTrue);
      await socket.close();
      socket.destroy();
    });

    test('reports an error for an unknown endpoint', () async {
      final HttpClient http = HttpClient();
      final HttpClientRequest request =
          await http.getUrl(Uri.parse('http://127.0.0.1:19100/api/nope'));
      final HttpClientResponse response = await request.close();
      expect(response.statusCode, HttpStatus.notFound);
      await response.drain<void>();
      http.close();
    });
  });
}
