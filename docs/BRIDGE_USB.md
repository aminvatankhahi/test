# اتصال USB بریج (پرینت + اسکن)

بریج روی ویندوز اجرا می‌شود، پرینترهای USB را از اسپولر ویندوز پیدا می‌کند، داده خام
ESC/POS را بدون درایور میانی برای آن‌ها می‌فرستد و بارکدهای اسکنر USB را برای اپ‌های
متصل پوش می‌کند. ساختار قبلی بریج تغییری نکرده و همه چیز از سه مسیر زیر در دسترس است:

| ترانسپورت | آدرس | کاربرد |
| --- | --- | --- |
| HTTP | `http://<ip>:9100/api/...` | درخواست/پاسخ (لیست پرینتر، چاپ) |
| WebSocket | `ws://<ip>:9100/ws` | دریافت زندهٔ بارکد + همان دستورها |
| TCP socket | `<ip>:9101` (JSON خط‌به‌خط) | کلاینت‌هایی که HTTP نمی‌خواهند |

## پرینت USB چطور کار می‌کند

`UsbPrinterService` (در `lib/bridge/usb_printer.dart`):

- کشف پرینترها با `EnumPrintersW` و تشخیص USB از روی نام پورت (`USB001`، `DOT4`).
- ارسال خام با `OpenPrinterW` → `StartDocPrinterW` (نوع داده `RAW`) → `WritePrinter`،
  یعنی بایت‌های ESC/POS دست‌نخورده به پرینتر حرارتی می‌رسند.
- روی لینوکس/مک از `/dev/usb/lp*` استفاده می‌شود تا همان API خارج از ویندوز هم تست شود.

`EscPos` (در `lib/bridge/escpos.dart`) سازندهٔ رسید است: `text`، `row`، `align`، `bold`،
`size`، `barcode`، `qr`، `cut` و `openDrawer` (کشوی پول).

> متن فارسی روی اکثر پرینترهای حرارتی با کدپیج پیش‌فرض چاپ نمی‌شود. برای فارسی
> رسید را به‌صورت تصویر رستر بفرست (فیلد `raw`) یا کدپیج عربی پرینتر را با
> `codePage` ست کن.

## اسکن USB چطور کار می‌کند

`UsbScannerService` (در `lib/bridge/usb_scanner.dart`) اسکنرهای USB حالت
keyboard-wedge (HID) را می‌خواند: کاراکترها را جمع می‌کند و با Enter/Tab یا بعد از
۱۶۰ میلی‌ثانیه سکوت، بارکد را منتشر می‌کند. چون فاصلهٔ کلیدها هم بررسی می‌شود، تایپ
معمولی کاربر به‌عنوان بارکد ثبت نمی‌شود.

نکته‌ها:

- اسکنر باید در حالت **HID keyboard** باشد (نه USB-COM). این حالت پیش‌فرض بیشتر
  اسکنرهای کافه‌ای است و در دفترچهٔ اسکنر با یک بارکد تنظیمی عوض می‌شود.
- پنجرهٔ بریج باید فوکوس داشته باشد (مثلاً روی سیستم صندوق باز بماند)؛ بارکد بعد از
  خواندن، بلافاصله روی WebSocket و سوکت برای همهٔ اپ‌ها پوش می‌شود.

## API

### `GET /api/health`

```json
{ "ok": true, "service": "mik-bridge", "scannerListening": true,
  "defaultPrinter": "XP-80C", "printers": 3, "usbPrinters": 1, "lastScan": null }
```

### `GET /api/printers?usbOnly=true`

```json
{ "ok": true, "printers": [
  { "name": "XP-80C", "port": "USB001", "driver": "POS-80",
    "transport": "usb", "online": true, "default": true }
]}
```

### `POST /api/print`

یکی از سه فیلد `raw` (base64 از بایت‌های ESC/POS)، `text` یا `receipt` لازم است.
`printer` را `"default"` بگذاری، اولین پرینتر USB آنلاین انتخاب می‌شود.

```json
{
  "printer": "XP-80C",
  "copies": 1,
  "receipt": {
    "title": "MIK CAFE",
    "width": 42,
    "lines": [
      { "label": "Espresso x2", "value": "120,000" },
      { "label": "Total", "value": "120,000", "bold": true },
      { "text": "Thank you", "align": "center" }
    ],
    "barcode": "1284",
    "qr": "https://mikcafe.example/invoice/1284",
    "openDrawer": true,
    "cut": true
  }
}
```

پاسخ: `{ "ok": true, "bytes": 412 }`

### بقیهٔ اندپوینت‌ها

- `POST /api/print/test` — برگهٔ آزمایشی روی پرینتر داده‌شده یا پیش‌فرض.
- `GET /api/scan/last` — آخرین بارکد خوانده‌شده.
- `POST /api/scan/simulate` با بدنهٔ `{"code":"1284"}` — برای تست بدون اسکنر.

### دستورهای WebSocket / TCP

همان قابلیت‌ها با JSON: `{"id":1,"action":"printers"}`،
`{"id":2,"action":"print","printer":"XP-80C","text":"hello"}`،
`{"id":3,"action":"printTest"}`، `{"action":"status"}`، `{"action":"lastScan"}`.
رویداد اسکن بدون درخواست پوش می‌شود:

```json
{ "event": "scan", "code": "1284", "source": "usbHid", "at": "2026-08-23T13:55:00.000" }
```

## استفاده در فلاتر (مایک‌کافه)

فایل `lib/client/mik_bridge_client.dart` را داخل مایک‌کافه کپی کن؛ فقط `dart:io`
لازم دارد و هیچ پکیج جدیدی نمی‌خواهد (روی وب کار نمی‌کند).

```dart
final bridge = MikBridgeClient(host: '192.168.1.20'); // آی‌پی سیستم صندوق

// ۱) پیدا کردن پرینترهای USB
final printers = await bridge.printers(usbOnly: true);
final printer = printers.firstWhere((p) => p.isOnline).name;

// ۲) چاپ فاکتور
await bridge.printReceipt(printer: printer, receipt: {
  'title': 'MIK CAFE',
  'lines': [
    {'label': 'Espresso x2', 'value': '120,000'},
    {'label': 'Total', 'value': '120,000', 'bold': true},
  ],
  'qr': 'https://mikcafe.example/invoice/1284',
});

// ۳) گرفتن زندهٔ بارکد اسکنر USB
bridge.scans().listen((scan) => addProductByBarcode(scan.code));
```

اگر خودت ESC/POS می‌سازی (مثلاً رسید فارسی به‌صورت تصویر):

```dart
await bridge.printRaw(printer: printer, data: myEscPosBytes);
```

نمونهٔ استفاده داخل ویجت برای اسکنر:

```dart
class BarcodeField extends StatefulWidget { /* ... */ }

class _BarcodeFieldState extends State<BarcodeField> {
  final _bridge = MikBridgeClient(host: '192.168.1.20');
  StreamSubscription<BridgeScan>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = _bridge.scans().listen((scan) {
      if (!mounted) return;
      context.read<CartCubit>().addByBarcode(scan.code);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _bridge.close();
    super.dispose();
  }
}
```

## نکته‌های راه‌اندازی روی ویندوز

- پرینتر USB باید در ویندوز نصب و در `Devices and printers` دیده شود؛ بریج از صف
  همان پرینتر استفاده می‌کند و RAW می‌فرستد.
- پورت‌های ۹۱۰۰ و ۹۱۰۱ باید در فایروال برای شبکهٔ محلی باز باشند تا موبایل‌ها و
  بقیهٔ اپ‌ها وصل شوند.
- برای تست سریع بدون سخت‌افزار: `POST /api/scan/simulate` و پرینتر
  `Microsoft Print to PDF`.
