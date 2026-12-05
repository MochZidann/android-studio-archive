import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pml14/main.dart';

void main() {
  testWidgets('HomeScreen renders module UI controls without overflow', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const Pml14App());
    await tester.pump();

    expect(find.text('Pml14'), findsOneWidget);
    expect(find.text('Edge Detection'), findsOneWidget);
    expect(find.text('TAKE PHOTO'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(find.byIcon(Icons.autorenew), findsOneWidget);

    final switchFinder = find.byType(Switch);
    expect(tester.widget<Switch>(switchFinder).value, isFalse);

    await tester.ensureVisible(switchFinder);
    await tester.tap(switchFinder);
    await tester.pump();
    expect(tester.widget<Switch>(switchFinder).value, isTrue);
  });
}
