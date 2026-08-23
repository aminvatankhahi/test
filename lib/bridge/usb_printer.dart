import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// How a printer is reachable from the bridge host.
enum PrinterTransport { usb, network, virtual, other }

/// A printer discovered on the machine that runs the bridge.
class BridgePrinter {
  const BridgePrinter({
    required this.name,
    required this.port,
    required this.driver,
    required this.transport,
    required this.isOnline,
    this.isDefault = false,
  });

  final String name;
  final String port;
  final String driver;
  final PrinterTransport transport;
  final bool isOnline;
  final bool isDefault;

  bool get isUsb => transport == PrinterTransport.usb;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'port': port,
        'driver': driver,
        'transport': transport.name,
        'online': isOnline,
        'default': isDefault,
      };
}

/// Discovers printers and sends raw ESC/POS payloads to them.
///
/// On Windows the spooler is used through `winspool.drv`, which covers printers
/// attached to `USBxxx` and `DOT4` ports as well as shared and network queues.
/// On POSIX hosts the USB printer character devices (`/dev/usb/lp*`) are used so
/// the same API can be exercised outside Windows.
class UsbPrinterService {
  UsbPrinterService();

  static const int _printerEnumLocal = 0x00000002;
  static const int _printerEnumConnections = 0x00000004;
  static const int _printerAttributeDefault = 0x00000004;
  static const int _printerStatusOffline = 0x00000080;
  static const int _printerStatusError = 0x00000002;
  static const int _printerStatusNotAvailable = 0x00001000;

  DynamicLibrary? _winspool;

  DynamicLibrary get _library =>
      _winspool ??= DynamicLibrary.open('winspool.drv');

  /// Lists every printer visible to the host, USB ones first.
  Future<List<BridgePrinter>> discover({bool usbOnly = false}) async {
    final List<BridgePrinter> printers =
        Platform.isWindows ? _discoverWindows() : await _discoverPosix();
    final List<BridgePrinter> result =
        usbOnly ? printers.where((BridgePrinter p) => p.isUsb).toList() : printers;
    result.sort((BridgePrinter a, BridgePrinter b) {
      if (a.isUsb != b.isUsb) {
        return a.isUsb ? -1 : 1;
      }
      return a.name.compareTo(b.name);
    });
    return result;
  }

  /// Sends [data] to [printerName] without any driver rendering.
  ///
  /// Returns the number of bytes accepted by the printer or port.
  Future<int> printRaw(
    String printerName,
    Uint8List data, {
    String documentName = 'MikBridge job',
    int copies = 1,
  }) async {
    if (data.isEmpty) {
      throw ArgumentError.value(data, 'data', 'payload is empty');
    }
    int written = 0;
    for (int i = 0; i < copies.clamp(1, 20); i++) {
      written += Platform.isWindows
          ? _printWindows(printerName, data, documentName)
          : await _printPosix(printerName, data);
    }
    return written;
  }

  List<BridgePrinter> _discoverWindows() {
    final _EnumPrinters enumPrinters = _library.lookupFunction<
        Int32 Function(Uint32, Pointer<Utf16>, Uint32, Pointer<Uint8>, Uint32,
            Pointer<Uint32>, Pointer<Uint32>),
        _EnumPrinters>('EnumPrintersW');

    final Pointer<Uint32> needed = calloc<Uint32>();
    final Pointer<Uint32> returned = calloc<Uint32>();
    final int flags = _printerEnumLocal | _printerEnumConnections;
    try {
      enumPrinters(flags, nullptr, 2, nullptr, 0, needed, returned);
      final int size = needed.value;
      if (size == 0) {
        return const <BridgePrinter>[];
      }
      final Pointer<Uint8> buffer = calloc<Uint8>(size);
      try {
        final int ok =
            enumPrinters(flags, nullptr, 2, buffer, size, needed, returned);
        if (ok == 0) {
          throw _win32Error('EnumPrintersW');
        }
        final Pointer<_PrinterInfo2> entries = buffer.cast<_PrinterInfo2>();
        return <BridgePrinter>[
          for (int i = 0; i < returned.value; i++) _mapWindowsPrinter(entries[i]),
        ];
      } finally {
        calloc.free(buffer);
      }
    } finally {
      calloc.free(needed);
      calloc.free(returned);
    }
  }

  BridgePrinter _mapWindowsPrinter(_PrinterInfo2 info) {
    final String port = _readUtf16(info.pPortName);
    final int status = info.status;
    final bool offline = status & _printerStatusOffline != 0 ||
        status & _printerStatusError != 0 ||
        status & _printerStatusNotAvailable != 0;
    return BridgePrinter(
      name: _readUtf16(info.pPrinterName),
      port: port,
      driver: _readUtf16(info.pDriverName),
      transport: _transportForPort(port),
      isOnline: !offline,
      isDefault: info.attributes & _printerAttributeDefault != 0,
    );
  }

  int _printWindows(String printerName, Uint8List data, String documentName) {
    final _OpenPrinter openPrinter = _library.lookupFunction<
        Int32 Function(Pointer<Utf16>, Pointer<IntPtr>, Pointer<Void>),
        _OpenPrinter>('OpenPrinterW');
    final _StartDocPrinter startDoc = _library.lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<_DocInfo1>),
        _StartDocPrinter>('StartDocPrinterW');
    final _PrinterHandleCall startPage = _library.lookupFunction<
        Int32 Function(IntPtr), _PrinterHandleCall>('StartPagePrinter');
    final _WritePrinter writePrinter = _library.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>),
        _WritePrinter>('WritePrinter');
    final _PrinterHandleCall endPage = _library.lookupFunction<
        Int32 Function(IntPtr), _PrinterHandleCall>('EndPagePrinter');
    final _PrinterHandleCall endDoc = _library.lookupFunction<
        Int32 Function(IntPtr), _PrinterHandleCall>('EndDocPrinter');
    final _PrinterHandleCall closePrinter = _library.lookupFunction<
        Int32 Function(IntPtr), _PrinterHandleCall>('ClosePrinter');

    final Pointer<Utf16> name = printerName.toNativeUtf16();
    final Pointer<IntPtr> handleOut = calloc<IntPtr>();
    final Pointer<_DocInfo1> docInfo = calloc<_DocInfo1>();
    final Pointer<Utf16> docName = documentName.toNativeUtf16();
    final Pointer<Utf16> dataType = 'RAW'.toNativeUtf16();
    final Pointer<Uint8> payload = calloc<Uint8>(data.length);
    final Pointer<Uint32> writtenOut = calloc<Uint32>();
    try {
      if (openPrinter(name, handleOut, nullptr) == 0) {
        throw _win32Error('OpenPrinterW($printerName)');
      }
      final int handle = handleOut.value;
      docInfo.ref
        ..pDocName = docName
        ..pOutputFile = nullptr
        ..pDatatype = dataType;
      if (startDoc(handle, 1, docInfo) == 0) {
        closePrinter(handle);
        throw _win32Error('StartDocPrinterW');
      }
      startPage(handle);
      payload.asTypedList(data.length).setAll(0, data);
      final int ok = writePrinter(handle, payload, data.length, writtenOut);
      final int written = writtenOut.value;
      endPage(handle);
      endDoc(handle);
      closePrinter(handle);
      if (ok == 0 || written != data.length) {
        throw _win32Error('WritePrinter');
      }
      return written;
    } finally {
      calloc.free(name);
      calloc.free(handleOut);
      calloc.free(docInfo);
      calloc.free(docName);
      calloc.free(dataType);
      calloc.free(payload);
      calloc.free(writtenOut);
    }
  }

  Future<List<BridgePrinter>> _discoverPosix() async {
    final List<BridgePrinter> printers = <BridgePrinter>[];
    for (final String path in <String>['/dev/usb', '/dev']) {
      final Directory dir = Directory(path);
      if (!dir.existsSync()) {
        continue;
      }
      for (final FileSystemEntity entity in dir.listSync()) {
        final String name = entity.uri.pathSegments.last;
        if (!name.startsWith('lp')) {
          continue;
        }
        printers.add(BridgePrinter(
          name: entity.path,
          port: entity.path,
          driver: 'raw',
          transport: PrinterTransport.usb,
          isOnline: true,
        ));
      }
    }
    return printers;
  }

  Future<int> _printPosix(String devicePath, Uint8List data) async {
    final File device = File(devicePath);
    if (!device.existsSync()) {
      throw StateError('printer device not found: $devicePath');
    }
    final RandomAccessFile handle = await device.open(mode: FileMode.writeOnlyAppend);
    try {
      await handle.writeFrom(data);
      await handle.flush();
    } finally {
      await handle.close();
    }
    return data.length;
  }

  PrinterTransport _transportForPort(String port) {
    final String value = port.toUpperCase();
    if (value.startsWith('USB') || value.startsWith('DOT4') || value.contains('USB')) {
      return PrinterTransport.usb;
    }
    if (value.startsWith('LPT') || value.startsWith('COM')) {
      return PrinterTransport.other;
    }
    if (value.startsWith('IP_') ||
        value.startsWith('WSD') ||
        RegExp(r'^\d+\.\d+\.\d+\.\d+').hasMatch(value)) {
      return PrinterTransport.network;
    }
    if (value.contains('PORTPROMPT') ||
        value.contains('NUL') ||
        value.contains('SHRFAX') ||
        value.startsWith('FILE')) {
      return PrinterTransport.virtual;
    }
    return PrinterTransport.other;
  }

  String _readUtf16(Pointer<Utf16> pointer) =>
      pointer == nullptr ? '' : pointer.toDartString();

  Error _win32Error(String call) =>
      StateError('$call failed with win32 error ${_lastError()}');

  int _lastError() {
    final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
    final int Function() getLastError =
        kernel32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');
    return getLastError();
  }
}

typedef _EnumPrinters = int Function(int flags, Pointer<Utf16> name, int level,
    Pointer<Uint8> buffer, int size, Pointer<Uint32> needed, Pointer<Uint32> returned);
typedef _OpenPrinter = int Function(
    Pointer<Utf16> name, Pointer<IntPtr> handle, Pointer<Void> defaults);
typedef _StartDocPrinter = int Function(int handle, int level, Pointer<_DocInfo1> info);
typedef _WritePrinter = int Function(
    int handle, Pointer<Uint8> buffer, int count, Pointer<Uint32> written);
typedef _PrinterHandleCall = int Function(int handle);

/// Mirrors the win32 `DOC_INFO_1W` structure.
final class _DocInfo1 extends Struct {
  external Pointer<Utf16> pDocName;
  external Pointer<Utf16> pOutputFile;
  external Pointer<Utf16> pDatatype;
}

/// Mirrors the win32 `PRINTER_INFO_2W` structure.
final class _PrinterInfo2 extends Struct {
  external Pointer<Utf16> pServerName;
  external Pointer<Utf16> pPrinterName;
  external Pointer<Utf16> pShareName;
  external Pointer<Utf16> pPortName;
  external Pointer<Utf16> pDriverName;
  external Pointer<Utf16> pComment;
  external Pointer<Utf16> pLocation;
  external Pointer<Void> pDevMode;
  external Pointer<Utf16> pSepFile;
  external Pointer<Utf16> pPrintProcessor;
  external Pointer<Utf16> pDatatype;
  external Pointer<Utf16> pParameters;
  external Pointer<Void> pSecurityDescriptor;

  @Uint32()
  external int attributes;
  @Uint32()
  external int priority;
  @Uint32()
  external int defaultPriority;
  @Uint32()
  external int startTime;
  @Uint32()
  external int untilTime;
  @Uint32()
  external int status;
  @Uint32()
  external int cJobs;
  @Uint32()
  external int averagePpm;
}
