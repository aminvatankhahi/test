import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:test/print_bridge_app.dart';

void main() {
  testWidgets('dashboard renders the bridge panels', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: PrintBridgeDashboard(autoStart: false),
      ),
    ));
    await tester.pump();

    expect(find.text('پرینترها'), findsWidgets);
    expect(find.text('آخرین بارکد'), findsOneWidget);
  });
}
