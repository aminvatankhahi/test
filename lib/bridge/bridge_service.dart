import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'escpos.dart';
import 'usb_printer.dart';
import 'usb_scanner.dart';

/// A print job described by a connected client.
class PrintJob {
  const PrintJob({
    required this.printer,
    required this.payload,
    this.copies = 1,
    this.documentName = 'MikBridge job',
  });

  final String printer;
  final Uint8List payload;
  final int copies;
  final String documentName;

  /// Builds a job from the JSON accepted by the socket and HTTP APIs.
  ///
  /// Exactly one payload field is required: `raw` (base64 ESC/POS), `text`
  /// (plain lines) or `receipt` (structured receipt description).
  factory PrintJob.fromJson(Map<String, dynamic> json) {
    final Object? printer = json['printer'];
    if (printer is! String || printer.isEmpty) {
      throw const FormatException('field "printer" is required');
    }
    final int copies = (json['copies'] as num?)?.toInt() ?? 1;
    final String documentName =
        json['documentName'] as String? ?? 'MikBridge job';

    Uint8List payload;
    if (json['raw'] != null) {
      payload = base64Decode(json['raw'] as String);
    } else if (json['text'] != null) {
      payload = (EscPos()
            ..reset()
            ..text(json['text'] as String)
            ..cut())
          .build();
    } else if (json['receipt'] != null) {
      payload = _buildReceipt(json['receipt'] as Map<String, dynamic>);
    } else {
      throw const FormatException('one of "raw", "text" or "receipt" is required');
    }
    return PrintJob(
      printer: printer,
      payload: payload,
      copies: copies,
      documentName: documentName,
    );
  }

  static Uint8List _buildReceipt(Map<String, dynamic> receipt) {
    final int width = (receipt['width'] as num?)?.toInt() ?? 42;
    final EscPos pos = EscPos(codePage: (receipt['codePage'] as num?)?.toInt() ?? 0)
      ..reset();

    final Object? title = receipt['title'];
    if (title is String && title.isNotEmpty) {
      pos
        ..align(PosAlign.center)
        ..bold(true)
        ..size(width: 2, height: 2)
        ..text(title)
        ..size()
        ..bold(false)
        ..align(PosAlign.left)
        ..rule(width: width);
    }

    for (final Object? line in (receipt['lines'] as List<dynamic>? ?? const <dynamic>[])) {
      if (line is String) {
        pos.text(line);
        continue;
      }
      final Map<String, dynamic> item = (line as Map).cast<String, dynamic>();
      final String? label = item['label'] as String?;
      pos
        ..align(_align(item['align'] as String?))
        ..bold(item['bold'] == true)
        ..size(
          width: (item['width'] as num?)?.toInt() ?? 1,
          height: (item['height'] as num?)?.toInt() ?? 1,
        );
      if (label != null) {
        pos.row(label, item['value']?.toString() ?? '', width: width);
      } else {
        pos.text(item['text']?.toString() ?? '');
      }
      pos
        ..size()
        ..bold(false)
        ..align(PosAlign.left);
    }

    final Object? barcode = receipt['barcode'];
    if (barcode is String && barcode.isNotEmpty) {
      pos
        ..align(PosAlign.center)
        ..barcode(barcode)
        ..align(PosAlign.left);
    }
    final Object? qr = receipt['qr'];
    if (qr is String && qr.isNotEmpty) {
      pos
        ..align(PosAlign.center)
        ..qr(qr)
        ..align(PosAlign.left);
    }
    if (receipt['openDrawer'] == true) {
      pos.openDrawer();
    }
    if (receipt['cut'] != false) {
      pos.cut();
    }
    return pos.build();
  }

  static PosAlign _align(String? value) {
    switch (value) {
      case 'center':
        return PosAlign.center;
      case 'right':
        return PosAlign.right;
      default:
        return PosAlign.left;
    }
  }
}

/// Severity of a bridge activity entry.
enum BridgeEventLevel { info, success, warning, error }

/// Something the bridge did, surfaced in the dashboard and to clients.
class BridgeEvent {
  BridgeEvent(this.message, {this.level = BridgeEventLevel.info, this.detail, DateTime? at})
      : at = at ?? DateTime.now();

  final String message;
  final String? detail;
  final BridgeEventLevel level;
  final DateTime at;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'message': message,
        'detail': detail,
        'level': level.name,
        'at': at.toIso8601String(),
      };
}

/// Owns the USB printer and scanner plumbing shared by every transport.
///
/// The socket server, the HTTP API and the dashboard all talk to this class, so
/// USB support behaves the same no matter how a client is connected.
class BridgeService {
  BridgeService({UsbPrinterService? printers, UsbScannerService? scanner})
      : _printers = printers ?? UsbPrinterService(),
        _scanner = scanner ?? UsbScannerService();

  final UsbPrinterService _printers;
  final UsbScannerService _scanner;
  final StreamController<BridgeEvent> _events =
      StreamController<BridgeEvent>.broadcast();

  List<BridgePrinter> _cache = const <BridgePrinter>[];
  String? _defaultPrinter;

  Stream<BridgeEvent> get events => _events.stream;
  Stream<ScanEvent> get scans => _scanner.scans;
  List<BridgePrinter> get printers => _cache;
  ScanEvent? get lastScan => _scanner.lastScan;
  bool get isScannerListening => _scanner.isListening;

  /// Printer used when a client omits the printer name.
  String? get defaultPrinter =>
      _defaultPrinter ??
      _cache
          .where((BridgePrinter p) => p.isUsb && p.isOnline)
          .map((BridgePrinter p) => p.name)
          .firstOrNull;

  set defaultPrinter(String? value) => _defaultPrinter = value;

  Future<void> start() async {
    _scanner.start();
    _scanner.scans.listen((ScanEvent scan) {
      _log('بارکد خوانده شد: ${scan.code}', level: BridgeEventLevel.success);
    });
    await refreshPrinters();
  }

  Future<List<BridgePrinter>> refreshPrinters({bool usbOnly = false}) async {
    try {
      _cache = await _printers.discover(usbOnly: usbOnly);
      final int usb = _cache.where((BridgePrinter p) => p.isUsb).length;
      _log('جست‌وجوی پرینترها کامل شد',
          detail: '${_cache.length} دستگاه، $usb مورد USB');
      return _cache;
    } catch (error) {
      _log('جست‌وجوی پرینترها ناموفق بود',
          detail: '$error', level: BridgeEventLevel.error);
      rethrow;
    }
  }

  /// Sends [job] to the printer, resolving the default printer when needed.
  Future<int> print(PrintJob job) async {
    final String target = job.printer == 'default'
        ? (defaultPrinter ?? (throw StateError('no USB printer available')))
        : job.printer;
    try {
      final int written = await _printers.printRaw(
        target,
        job.payload,
        documentName: job.documentName,
        copies: job.copies,
      );
      _log('چاپ انجام شد',
          detail: '$target • $written بایت', level: BridgeEventLevel.success);
      return written;
    } catch (error) {
      _log('چاپ ناموفق بود',
          detail: '$target • $error', level: BridgeEventLevel.error);
      rethrow;
    }
  }

  /// Prints the bridge self test page on [printer].
  Future<int> printTestPage(String printer) {
    final EscPos pos = EscPos()
      ..reset()
      ..align(PosAlign.center)
      ..bold(true)
      ..size(width: 2, height: 2)
      ..text('MIK BRIDGE')
      ..size()
      ..bold(false)
      ..text('USB test page')
      ..rule()
      ..align(PosAlign.left)
      ..row('Printer', printer)
      ..row('Time', DateTime.now().toIso8601String())
      ..feed()
      ..align(PosAlign.center)
      ..barcode('MIKBRIDGE')
      ..cut();
    return print(PrintJob(
      printer: printer,
      payload: pos.build(),
      documentName: 'MikBridge test page',
    ));
  }

  void simulateScan(String code) => _scanner.injectScan(code);

  Map<String, dynamic> status() => <String, dynamic>{
        'ok': true,
        'service': 'mik-bridge',
        'version': 1,
        'scannerListening': _scanner.isListening,
        'defaultPrinter': defaultPrinter,
        'printers': _cache.length,
        'usbPrinters': _cache.where((BridgePrinter p) => p.isUsb).length,
        'lastScan': _scanner.lastScan?.toJson(),
      };

  Future<void> dispose() async {
    await _scanner.dispose();
    await _events.close();
  }

  void _log(String message, {String? detail, BridgeEventLevel level = BridgeEventLevel.info}) {
    if (!_events.isClosed) {
      _events.add(BridgeEvent(message, detail: detail, level: level));
    }
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
