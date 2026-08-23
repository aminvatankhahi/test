import 'dart:async';

import 'package:flutter/material.dart';

import 'bridge/bridge_server.dart';
import 'bridge/bridge_service.dart';
import 'bridge/usb_printer.dart';
import 'bridge/usb_scanner.dart';

class AppColors {
  static const background = Color(0xFFF5F7FB);
  static const surface = Colors.white;
  static const sidebar = Color(0xFF111827);
  static const sidebarMuted = Color(0xFF94A3B8);
  static const primary = Color(0xFF2563EB);
  static const primarySoft = Color(0xFFEFF6FF);
  static const success = Color(0xFF16A34A);
  static const successSoft = Color(0xFFF0FDF4);
  static const warning = Color(0xFFF59E0B);
  static const danger = Color(0xFFDC2626);
  static const text = Color(0xFF172033);
  static const muted = Color(0xFF667085);
  static const border = Color(0xFFE4E7EC);
}

class PrintBridgeDashboard extends StatefulWidget {
  const PrintBridgeDashboard({super.key, this.autoStart = true});

  /// Starts the USB services and the socket/HTTP servers as soon as the
  /// dashboard is mounted.
  final bool autoStart;

  @override
  State<PrintBridgeDashboard> createState() => _PrintBridgeDashboardState();
}

class _PrintBridgeDashboardState extends State<PrintBridgeDashboard> {
  final BridgeService _service = BridgeService();
  late final BridgeServer _server = BridgeServer(_service);

  StreamSubscription<BridgeEvent>? _eventSubscription;
  StreamSubscription<ScanEvent>? _scanSubscription;

  bool _bridgeRunning = false;
  bool _discovering = false;
  bool _autoStart = true;
  bool _minimizeToTray = true;
  int _selectedPage = 0;
  int _selectedPrinter = 0;

  List<PrinterInfo> _printers = const [];
  final List<ActivityItem> _activities = [];
  ScanEvent? _lastScan;

  @override
  void initState() {
    super.initState();
    _eventSubscription = _service.events.listen(_onBridgeEvent);
    _scanSubscription = _service.scans.listen((scan) {
      setState(() => _lastScan = scan);
    });
    if (widget.autoStart) {
      _startBridge();
    }
  }

  @override
  void dispose() {
    _eventSubscription?.cancel();
    _scanSubscription?.cancel();
    _server.stop();
    _service.dispose();
    super.dispose();
  }

  void _onBridgeEvent(BridgeEvent event) {
    if (!mounted) {
      return;
    }
    setState(() {
      _activities.insert(
        0,
        ActivityItem(
          title: event.message,
          subtitle: [event.detail, _formatTime(event.at)]
              .whereType<String>()
              .join(' • '),
          type: switch (event.level) {
            BridgeEventLevel.success => ActivityType.success,
            BridgeEventLevel.warning => ActivityType.warning,
            BridgeEventLevel.error => ActivityType.warning,
            BridgeEventLevel.info => ActivityType.info,
          },
        ),
      );
      if (_activities.length > 40) {
        _activities.removeRange(40, _activities.length);
      }
      _printers = _service.printers.map(_toPrinterInfo).toList();
      if (_selectedPrinter >= _printers.length) {
        _selectedPrinter = 0;
      }
    });
  }

  Future<void> _startBridge() async {
    try {
      await _service.start();
      await _server.start();
      if (!mounted) {
        return;
      }
      setState(() => _bridgeRunning = true);
      _onBridgeEvent(BridgeEvent(
        'سرویس Bridge اجرا شد',
        detail: 'HTTP $kBridgeHttpPort • Socket $kBridgeSocketPort',
        level: BridgeEventLevel.success,
      ));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _bridgeRunning = false);
      _onBridgeEvent(BridgeEvent('اجرای سرویس ناموفق بود',
          detail: '$error', level: BridgeEventLevel.error));
    }
  }

  Future<void> _toggleBridge() async {
    if (_bridgeRunning) {
      await _server.stop();
      if (!mounted) {
        return;
      }
      setState(() => _bridgeRunning = false);
      _onBridgeEvent(BridgeEvent('سرویس Bridge متوقف شد',
          level: BridgeEventLevel.warning));
      return;
    }
    await _startBridge();
  }

  Future<void> _discoverPrinters() async {
    if (_discovering) {
      return;
    }
    setState(() => _discovering = true);
    try {
      final printers = await _service.refreshPrinters();
      if (!mounted) {
        return;
      }
      setState(() {
        _printers = printers.map(_toPrinterInfo).toList();
        if (_selectedPrinter >= _printers.length) {
          _selectedPrinter = 0;
        }
      });
    } catch (error) {
      _showMessage('جست‌وجوی پرینترها ناموفق بود: $error');
    } finally {
      if (mounted) {
        setState(() => _discovering = false);
      }
    }
  }

  Future<void> _testPrint() async {
    if (_printers.isEmpty) {
      _showMessage('هیچ پرینتری شناسایی نشده است.');
      return;
    }
    final printer = _printers[_selectedPrinter];
    try {
      await _service.printTestPage(printer.name);
      _showMessage('چاپ آزمایشی برای ${printer.name} ارسال شد.');
    } catch (error) {
      _showMessage('چاپ آزمایشی ناموفق بود: $error');
    }
  }

  PrinterInfo _toPrinterInfo(BridgePrinter printer) {
    final transport = switch (printer.transport) {
      PrinterTransport.usb => 'USB',
      PrinterTransport.network => 'شبکه',
      PrinterTransport.virtual => 'مجازی',
      PrinterTransport.other => 'سایر',
    };
    return PrinterInfo(
      name: printer.name,
      detail: '${printer.port} • $transport',
      isOnline: printer.isOnline,
    );
  }

  String _formatTime(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          width: 440,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final showSidebar = constraints.maxWidth >= 980;
          return Row(
            textDirection: TextDirection.ltr,
            children: [
              if (showSidebar)
                AppSidebar(
                  selectedIndex: _selectedPage,
                  onSelected: (index) => setState(() => _selectedPage = index),
                ),
              Expanded(
                child: Column(
                  textDirection: TextDirection.rtl,
                  children: [
                    DashboardHeader(
                      showMenuButton: !showSidebar,
                      bridgeRunning: _bridgeRunning,
                      onMenuPressed: () {
                        _showMessage(
                          'منوی اصلی در نسخه فشرده نمایش داده می‌شود.',
                        );
                      },
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          constraints.maxWidth < 700 ? 16 : 28,
                          8,
                          constraints.maxWidth < 700 ? 16 : 28,
                          28,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1440),
                            child: _DashboardContent(
                              bridgeRunning: _bridgeRunning,
                              discovering: _discovering,
                              lastScan: _lastScan,
                              autoStart: _autoStart,
                              minimizeToTray: _minimizeToTray,
                              printers: _printers,
                              selectedPrinter: _selectedPrinter,
                              activities: _activities,
                              onToggleBridge: _toggleBridge,
                              onDiscover: _discoverPrinters,
                              onTestPrint: _testPrint,
                              onPrinterSelected: (index) {
                                setState(() => _selectedPrinter = index);
                              },
                              onAutoStartChanged: (value) {
                                setState(() => _autoStart = value);
                              },
                              onMinimizeChanged: (value) {
                                setState(() => _minimizeToTray = value);
                              },
                              onClearActivities: () {
                                setState(() => _activities.clear());
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class AppSidebar extends StatelessWidget {
  const AppSidebar({
    required this.selectedIndex,
    required this.onSelected,
    super.key,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  static const _items = [
    (Icons.dashboard_rounded, 'داشبورد'),
    (Icons.print_rounded, 'پرینترها'),
    (Icons.receipt_long_rounded, 'گزارش‌ها'),
    (Icons.settings_rounded, 'تنظیمات'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 238,
      color: AppColors.sidebar,
      padding: const EdgeInsets.fromLTRB(18, 24, 18, 20),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _Brand(),
            const SizedBox(height: 36),
            for (var index = 0; index < _items.length; index++)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: _SidebarItem(
                  icon: _items[index].$1,
                  label: _items[index].$2,
                  selected: selectedIndex == index,
                  onTap: () => onSelected(index),
                ),
              ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF1D2939),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF344054)),
              ),
              child: const Row(
                children: [
                  _StatusDot(color: Color(0xFF4ADE80)),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'سیستم آماده است',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          'نسخه ۱.۰.۰',
                          style: TextStyle(
                            color: AppColors.sidebarMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(13),
          ),
          child: const Icon(Icons.print_rounded, color: Colors.white, size: 24),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Print Bridge',
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.2,
                ),
              ),
              SizedBox(height: 3),
              Text(
                'مدیریت اتصال پرینتر',
                style: TextStyle(color: AppColors.sidebarMuted, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary : Colors.transparent,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                icon,
                color: selected ? Colors.white : AppColors.sidebarMuted,
                size: 20,
              ),
              const SizedBox(width: 12),
              Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.white : const Color(0xFFD0D5DD),
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DashboardHeader extends StatelessWidget {
  const DashboardHeader({
    required this.showMenuButton,
    required this.bridgeRunning,
    required this.onMenuPressed,
    super.key,
  });

  final bool showMenuButton;
  final bool bridgeRunning;
  final VoidCallback onMenuPressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          if (showMenuButton) ...[
            IconButton(
              onPressed: onMenuPressed,
              icon: const Icon(Icons.menu_rounded),
              tooltip: 'منو',
            ),
            const SizedBox(width: 8),
          ],
          const Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'داشبورد اتصال پرینتر',
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.3,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'وضعیت سرویس و دستگاه‌های متصل را مدیریت کنید',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          _ConnectionBadge(isOnline: bridgeRunning),
          const SizedBox(width: 12),
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(
              Icons.notifications_none_rounded,
              color: AppColors.muted,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }
}

class _DashboardContent extends StatelessWidget {
  const _DashboardContent({
    required this.bridgeRunning,
    required this.discovering,
    required this.lastScan,
    required this.autoStart,
    required this.minimizeToTray,
    required this.printers,
    required this.selectedPrinter,
    required this.activities,
    required this.onToggleBridge,
    required this.onDiscover,
    required this.onTestPrint,
    required this.onPrinterSelected,
    required this.onAutoStartChanged,
    required this.onMinimizeChanged,
    required this.onClearActivities,
  });

  final bool bridgeRunning;
  final bool discovering;
  final ScanEvent? lastScan;
  final bool autoStart;
  final bool minimizeToTray;
  final List<PrinterInfo> printers;
  final int selectedPrinter;
  final List<ActivityItem> activities;
  final VoidCallback onToggleBridge;
  final VoidCallback onDiscover;
  final VoidCallback onTestPrint;
  final ValueChanged<int> onPrinterSelected;
  final ValueChanged<bool> onAutoStartChanged;
  final ValueChanged<bool> onMinimizeChanged;
  final VoidCallback onClearActivities;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 930;
        return Column(
          children: [
            const SizedBox(height: 20),
            _ServiceHero(running: bridgeRunning, onToggle: onToggleBridge),
            const SizedBox(height: 18),
            _SummaryGrid(
              bridgeRunning: bridgeRunning,
              printer: printers.isEmpty
                  ? const PrinterInfo(
                      name: 'یافت نشد',
                      detail: 'پرینتری شناسایی نشده است',
                      isOnline: false,
                    )
                  : printers[selectedPrinter.clamp(0, printers.length - 1)],
              printerCount: printers.length,
              usbCount: printers
                  .where((item) => item.detail.contains('USB'))
                  .length,
              lastScan: lastScan,
            ),
            const SizedBox(height: 18),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 6,
                    child: _PrintersPanel(
                      printers: printers,
                      selectedPrinter: selectedPrinter,
                      discovering: discovering,
                      onSelected: onPrinterSelected,
                      onDiscover: onDiscover,
                      onTestPrint: onTestPrint,
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    flex: 4,
                    child: _ActivityPanel(
                      activities: activities,
                      onClear: onClearActivities,
                    ),
                  ),
                ],
              )
            else ...[
              _PrintersPanel(
                printers: printers,
                selectedPrinter: selectedPrinter,
                discovering: discovering,
                onSelected: onPrinterSelected,
                onDiscover: onDiscover,
                onTestPrint: onTestPrint,
              ),
              const SizedBox(height: 18),
              _ActivityPanel(
                activities: activities,
                onClear: onClearActivities,
              ),
            ],
            const SizedBox(height: 18),
            _QuickSettings(
              autoStart: autoStart,
              minimizeToTray: minimizeToTray,
              onAutoStartChanged: onAutoStartChanged,
              onMinimizeChanged: onMinimizeChanged,
            ),
          ],
        );
      },
    );
  }
}

class _ServiceHero extends StatelessWidget {
  const _ServiceHero({required this.running, required this.onToggle});

  final bool running;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: running
              ? const [Color(0xFF1D4ED8), Color(0xFF2563EB)]
              : const [Color(0xFF475467), Color(0xFF344054)],
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: (running ? AppColors.primary : AppColors.muted).withAlpha(
              44,
            ),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 620;
          final status = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(28),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white.withAlpha(44)),
                ),
                child: Icon(
                  running ? Icons.link_rounded : Icons.link_off_rounded,
                  color: Colors.white,
                  size: 27,
                ),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      running
                          ? 'سرویس Bridge فعال است'
                          : 'سرویس Bridge متوقف است',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      running
                          ? 'آماده دریافت و ارسال درخواست‌های چاپ'
                          : 'درخواست‌های چاپ تا اجرای مجدد دریافت نمی‌شوند',
                      style: const TextStyle(
                        color: Color(0xFFDCE8FF),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final action = FilledButton.icon(
            onPressed: onToggle,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: running ? AppColors.danger : AppColors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: Icon(
              running ? Icons.stop_circle_outlined : Icons.play_circle_outline,
              size: 20,
            ),
            label: Text(
              running ? 'توقف سرویس' : 'اجرای سرویس',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          );

          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [status, const SizedBox(height: 20), action],
            );
          }
          return Row(
            children: [
              Expanded(child: status),
              action,
            ],
          );
        },
      ),
    );
  }
}

class _SummaryGrid extends StatelessWidget {
  const _SummaryGrid({
    required this.bridgeRunning,
    required this.printer,
    required this.printerCount,
    required this.usbCount,
    required this.lastScan,
  });

  final bool bridgeRunning;
  final PrinterInfo printer;
  final int printerCount;
  final int usbCount;
  final ScanEvent? lastScan;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 820
            ? 3
            : constraints.maxWidth >= 520
            ? 2
            : 1;
        const spacing = 14.0;
        final width =
            (constraints.maxWidth - ((columns - 1) * spacing)) / columns;
        final cards = [
          _SummaryCard(
            title: 'وضعیت اتصال',
            value: bridgeRunning ? 'متصل' : 'قطع',
            detail: bridgeRunning
                ? 'localhost:$kBridgeHttpPort'
                : 'سرویس متوقف است',
            icon: Icons.wifi_tethering_rounded,
            color: bridgeRunning ? AppColors.success : AppColors.danger,
            softColor: bridgeRunning
                ? AppColors.successSoft
                : const Color(0xFFFEF2F2),
          ),
          _SummaryCard(
            title: 'پرینتر پیش‌فرض',
            value: printer.name,
            detail: printer.isOnline ? 'آماده چاپ' : 'آفلاین',
            icon: Icons.print_rounded,
            color: AppColors.primary,
            softColor: AppColors.primarySoft,
          ),
          _SummaryCard(
            title: 'دستگاه‌های شناسایی‌شده',
            value: '$printerCount پرینتر',
            detail: '$usbCount دستگاه USB',
            icon: Icons.device_hub_rounded,
            color: const Color(0xFF7C3AED),
            softColor: const Color(0xFFF5F3FF),
          ),
          _SummaryCard(
            title: 'آخرین بارکد',
            value: lastScan?.code ?? 'بدون اسکن',
            detail: lastScan == null
                ? 'اسکنر USB آماده دریافت است'
                : 'اسکنر USB • ${lastScan!.source.name}',
            icon: Icons.qr_code_scanner_rounded,
            color: const Color(0xFF0E9384),
            softColor: const Color(0xFFECFDF5),
          ),
        ];
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.title,
    required this.value,
    required this.detail,
    required this.icon,
    required this.color,
    required this.softColor,
  });

  final String title;
  final String value;
  final String detail;
  final IconData icon;
  final Color color;
  final Color softColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 128,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: softColor,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(color: AppColors.muted, fontSize: 11),
                ),
                const SizedBox(height: 7),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: detail == 'آفلاین'
                        ? AppColors.danger
                        : AppColors.muted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PrintersPanel extends StatelessWidget {
  const _PrintersPanel({
    required this.printers,
    required this.selectedPrinter,
    required this.discovering,
    required this.onSelected,
    required this.onDiscover,
    required this.onTestPrint,
  });

  final List<PrinterInfo> printers;
  final int selectedPrinter;
  final bool discovering;
  final ValueChanged<int> onSelected;
  final VoidCallback onDiscover;
  final VoidCallback onTestPrint;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'پرینترها',
      subtitle: 'انتخاب دستگاه پیش‌فرض برای ارسال چاپ',
      action: OutlinedButton.icon(
        onPressed: discovering ? null : onDiscover,
        icon: discovering
            ? const SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh_rounded, size: 18),
        label: Text(discovering ? 'در حال جست‌وجو' : 'جست‌وجوی مجدد'),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.primary,
          side: const BorderSide(color: AppColors.border),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      child: Column(
        children: [
          for (var index = 0; index < printers.length; index++) ...[
            _PrinterRow(
              printer: printers[index],
              selected: selectedPrinter == index,
              onTap: () => onSelected(index),
            ),
            if (index != printers.length - 1)
              const Divider(height: 1, color: AppColors.border),
          ],
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onTestPrint,
              icon: const Icon(Icons.description_outlined, size: 19),
              label: const Text('ارسال چاپ آزمایشی'),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PrinterRow extends StatelessWidget {
  const _PrinterRow({
    required this.printer,
    required this.selected,
    required this.onTap,
  });

  final PrinterInfo printer;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
        decoration: BoxDecoration(
          color: selected ? AppColors.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? const Color(0xFFBFDBFE) : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: selected ? Colors.white : AppColors.background,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                Icons.print_rounded,
                color: selected ? AppColors.primary : AppColors.muted,
                size: 21,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          printer.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            color: AppColors.text,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _StatusDot(
                        color: printer.isOnline
                            ? AppColors.success
                            : AppColors.muted,
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    printer.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: selected ? AppColors.primary : Colors.transparent,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? AppColors.primary : AppColors.border,
                  width: 2,
                ),
              ),
              child: selected
                  ? const Icon(
                      Icons.check_rounded,
                      color: Colors.white,
                      size: 14,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivityPanel extends StatelessWidget {
  const _ActivityPanel({required this.activities, required this.onClear});

  final List<ActivityItem> activities;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'فعالیت‌های اخیر',
      subtitle: 'آخرین رویدادهای سرویس',
      action: TextButton(
        onPressed: activities.isEmpty ? null : onClear,
        child: const Text('پاک کردن'),
      ),
      child: activities.isEmpty
          ? const SizedBox(
              height: 228,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.inbox_outlined,
                      color: AppColors.sidebarMuted,
                      size: 32,
                    ),
                    SizedBox(height: 9),
                    Text(
                      'رویدادی ثبت نشده است',
                      style: TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                for (
                  var index = 0;
                  index < activities.length && index < 4;
                  index++
                ) ...[
                  _ActivityRow(item: activities[index]),
                  if (index != activities.length - 1 && index < 3)
                    const Divider(height: 1, color: AppColors.border),
                ],
              ],
            ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.item});

  final ActivityItem item;

  @override
  Widget build(BuildContext context) {
    final (color, background, icon) = switch (item.type) {
      ActivityType.success => (
        AppColors.success,
        AppColors.successSoft,
        Icons.check_rounded,
      ),
      ActivityType.warning => (
        AppColors.warning,
        const Color(0xFFFFFBEB),
        Icons.warning_amber_rounded,
      ),
      ActivityType.info => (
        AppColors.primary,
        AppColors.primarySoft,
        Icons.sync_rounded,
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item.subtitle,
                  style: const TextStyle(color: AppColors.muted, fontSize: 10),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickSettings extends StatelessWidget {
  const _QuickSettings({
    required this.autoStart,
    required this.minimizeToTray,
    required this.onAutoStartChanged,
    required this.onMinimizeChanged,
  });

  final bool autoStart;
  final bool minimizeToTray;
  final ValueChanged<bool> onAutoStartChanged;
  final ValueChanged<bool> onMinimizeChanged;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'تنظیمات سریع',
      subtitle: 'رفتار برنامه در ویندوز',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final autoStartTile = _SettingTile(
            icon: Icons.power_settings_new_rounded,
            title: 'اجرا با شروع ویندوز',
            subtitle: 'Bridge پس از ورود به ویندوز خودکار اجرا شود',
            value: autoStart,
            onChanged: onAutoStartChanged,
          );
          final trayTile = _SettingTile(
            icon: Icons.move_to_inbox_rounded,
            title: 'جمع‌شدن در System Tray',
            subtitle: 'با بستن پنجره، سرویس در پس‌زمینه فعال بماند',
            value: minimizeToTray,
            onChanged: onMinimizeChanged,
          );

          if (constraints.maxWidth >= 700) {
            return Row(
              children: [
                Expanded(child: autoStartTile),
                const SizedBox(width: 16),
                Expanded(child: trayTile),
              ],
            );
          }
          return Column(
            children: [autoStartTile, const SizedBox(height: 12), trayTile],
          );
        },
      ),
    );
  }
}

class _SettingTile extends StatelessWidget {
  const _SettingTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: AppColors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 10,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({
    required this.title,
    required this.subtitle,
    required this.child,
    this.action,
  });

  final String title;
  final String subtitle;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              if (action != null) action!,
            ],
          ),
          const SizedBox(height: 17),
          child,
        ],
      ),
    );
  }
}

class _ConnectionBadge extends StatelessWidget {
  const _ConnectionBadge({required this.isOnline});

  final bool isOnline;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: isOnline ? AppColors.successSoft : const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isOnline ? const Color(0xFFBBF7D0) : const Color(0xFFFECACA),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StatusDot(color: isOnline ? AppColors.success : AppColors.danger),
          const SizedBox(width: 7),
          Text(
            isOnline ? 'Bridge آنلاین' : 'Bridge آفلاین',
            style: TextStyle(
              color: isOnline ? const Color(0xFF15803D) : AppColors.danger,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class PrinterInfo {
  const PrinterInfo({
    required this.name,
    required this.detail,
    required this.isOnline,
  });

  final String name;
  final String detail;
  final bool isOnline;
}

class ActivityItem {
  const ActivityItem({
    required this.title,
    required this.subtitle,
    required this.type,
  });

  final String title;
  final String subtitle;
  final ActivityType type;
}

enum ActivityType { success, warning, info }
