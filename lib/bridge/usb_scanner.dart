import 'dart:async';

import 'package:flutter/services.dart';

/// Where a scan came from.
enum ScanSource { usbHid, manual }

/// A single barcode read by a scanner attached to the bridge host.
class ScanEvent {
  ScanEvent({required this.code, required this.source, DateTime? at})
      : at = at ?? DateTime.now();

  final String code;
  final ScanSource source;
  final DateTime at;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'code': code,
        'source': source.name,
        'at': at.toIso8601String(),
      };
}

/// Captures barcodes from USB scanners that work as a keyboard wedge (HID).
///
/// Such scanners type the barcode and finish with Enter or Tab. Keystrokes are
/// only treated as a scan when they arrive faster than a human types, so the
/// bridge window stays usable while a scanner is connected. Scanners configured
/// for USB-COM mode should be switched to HID keyboard mode in their manual.
class UsbScannerService {
  UsbScannerService({
    this.minLength = 3,
    this.maxInterKeyGap = const Duration(milliseconds: 90),
    this.idleFlush = const Duration(milliseconds: 160),
  });

  /// Shortest payload accepted as a barcode.
  final int minLength;

  /// Largest delay between two keystrokes of the same scan.
  final Duration maxInterKeyGap;

  /// Time after the last keystroke before a suffix-less scanner is flushed.
  final Duration idleFlush;

  final StreamController<ScanEvent> _events =
      StreamController<ScanEvent>.broadcast();
  final StringBuffer _pending = StringBuffer();

  Timer? _idleTimer;
  DateTime? _lastKeyAt;
  bool _listening = false;
  ScanEvent? _lastScan;

  Stream<ScanEvent> get scans => _events.stream;

  ScanEvent? get lastScan => _lastScan;

  bool get isListening => _listening;

  void start() {
    if (_listening) {
      return;
    }
    _listening = true;
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  void stop() {
    if (!_listening) {
      return;
    }
    _listening = false;
    HardwareKeyboard.instance.removeHandler(_onKey);
    _reset();
  }

  /// Publishes [code] as if a scanner had read it.
  void injectScan(String code, {ScanSource source = ScanSource.manual}) {
    final String value = code.trim();
    if (value.isEmpty) {
      return;
    }
    _emit(value, source);
  }

  Future<void> dispose() async {
    stop();
    await _events.close();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) {
      return false;
    }
    final DateTime now = DateTime.now();
    final DateTime? previous = _lastKeyAt;
    _lastKeyAt = now;
    if (previous != null && now.difference(previous) > maxInterKeyGap) {
      _pending.clear();
    }

    final bool isTerminator = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.tab;
    if (isTerminator) {
      return _flush();
    }

    final String? character = event.character;
    if (character == null || character.length != 1 || character.codeUnitAt(0) < 0x20) {
      return false;
    }
    _pending.write(character);
    _idleTimer?.cancel();
    _idleTimer = Timer(idleFlush, _flush);
    return false;
  }

  bool _flush() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final String code = _pending.toString().trim();
    _pending.clear();
    if (code.length < minLength) {
      return false;
    }
    _emit(code, ScanSource.usbHid);
    return true;
  }

  void _emit(String code, ScanSource source) {
    final ScanEvent event = ScanEvent(code: code, source: source);
    _lastScan = event;
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  void _reset() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _pending.clear();
    _lastKeyAt = null;
  }
}
