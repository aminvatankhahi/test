import 'dart:convert';
import 'dart:typed_data';

/// Text alignment supported by ESC/POS printers.
enum PosAlign { left, center, right }

/// Barcode symbologies exposed through `GS k`.
enum PosBarcode { upcA, upcE, ean13, ean8, code39, itf, codabar, code93, code128 }

/// Builds raw ESC/POS byte streams for thermal receipt printers.
///
/// The output is meant to be handed to a printer that accepts RAW data, either
/// through the Windows spooler or by writing straight to a USB device node.
class EscPos {
  EscPos({this.codePage = 0});

  /// ESC/POS code page selected with `ESC t n` before text is written.
  final int codePage;

  final BytesBuilder _buffer = BytesBuilder();

  static const int _esc = 0x1B;
  static const int _gs = 0x1D;
  static const int _lf = 0x0A;

  EscPos reset() {
    _buffer.add([_esc, 0x40]);
    _buffer.add([_esc, 0x74, codePage]);
    return this;
  }

  EscPos align(PosAlign value) {
    _buffer.add([_esc, 0x61, value.index]);
    return this;
  }

  EscPos bold(bool enabled) {
    _buffer.add([_esc, 0x45, enabled ? 1 : 0]);
    return this;
  }

  EscPos underline(bool enabled) {
    _buffer.add([_esc, 0x2D, enabled ? 1 : 0]);
    return this;
  }

  /// Character magnification, where 1 is the printer default size.
  EscPos size({int width = 1, int height = 1}) {
    final int w = (width.clamp(1, 8) - 1) << 4;
    final int h = height.clamp(1, 8) - 1;
    _buffer.add([_gs, 0x21, w | h]);
    return this;
  }

  EscPos text(String value, {bool newLine = true}) {
    _buffer.add(latin1.encode(_toPrintable(value)));
    if (newLine) {
      _buffer.addByte(_lf);
    }
    return this;
  }

  EscPos feed([int lines = 1]) {
    for (int i = 0; i < lines; i++) {
      _buffer.addByte(_lf);
    }
    return this;
  }

  /// Prints a full width separator, e.g. `------------`.
  EscPos rule({int width = 42, String char = '-'}) {
    return text(char * width);
  }

  /// Prints `label` on the leading edge and `value` on the trailing edge.
  EscPos row(String label, String value, {int width = 42}) {
    final String left = _toPrintable(label);
    final String right = _toPrintable(value);
    final int gap = width - left.length - right.length;
    return text(gap > 0 ? '$left${' ' * gap}$right' : '$left $right');
  }

  EscPos barcode(String data, {PosBarcode type = PosBarcode.code128, int height = 64}) {
    _buffer.add([_gs, 0x68, height.clamp(1, 255)]);
    _buffer.add([_gs, 0x48, 0x02]);
    final List<int> payload = type == PosBarcode.code128
        ? <int>[0x7B, 0x42, ...latin1.encode(data)]
        : latin1.encode(data);
    _buffer.add([_gs, 0x6B, 0x41 + type.index, payload.length, ...payload]);
    return this;
  }

  EscPos qr(String data, {int moduleSize = 6}) {
    final List<int> payload = utf8.encode(data);
    final int length = payload.length + 3;
    _buffer.add([_gs, 0x28, 0x6B, 0x04, 0x00, 0x31, 0x41, 0x32, 0x00]);
    _buffer.add([_gs, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x43, moduleSize.clamp(1, 16)]);
    _buffer.add([_gs, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x45, 0x30]);
    _buffer.add([_gs, 0x28, 0x6B, length & 0xFF, (length >> 8) & 0xFF, 0x31, 0x50, 0x30, ...payload]);
    _buffer.add([_gs, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x51, 0x30]);
    return this;
  }

  EscPos cut({bool partial = true}) {
    feed(3);
    _buffer.add([_gs, 0x56, partial ? 0x42 : 0x41, 0x00]);
    return this;
  }

  /// Fires the cash drawer kick-out connected to the printer.
  EscPos openDrawer({int pin = 0}) {
    _buffer.add([_esc, 0x70, pin == 0 ? 0x00 : 0x01, 0x19, 0xFA]);
    return this;
  }

  Uint8List build() => _buffer.toBytes();

  /// Drops code units the single byte ESC/POS text path cannot represent.
  ///
  /// Persian receipts should be sent as a raster image or printed by a printer
  /// with an Arabic code page; this keeps mixed content from corrupting output.
  String _toPrintable(String value) {
    final StringBuffer out = StringBuffer();
    for (final int unit in value.codeUnits) {
      out.writeCharCode(unit <= 0xFF ? unit : 0x3F);
    }
    return out.toString();
  }
}
