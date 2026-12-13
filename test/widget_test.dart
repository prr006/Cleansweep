import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cleansweep/cleanup_panel.dart';
import 'package:cleansweep/core.dart';

void main() {
  testWidgets('only a confirmed eligible preview is dispatched',
      (tester) async {
    FoundFile row(String name, Safety s) => FoundFile(
        File('/synthetic/$name.tmp'),
        9,
        s,
        'Cache',
        'Synthetic',
        DateTime(2000));
    final eligible = row('one', Safety.green);
    final calls = <List<FoundFile>>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CleanupPanel(
                files: [
          eligible,
          row('protected', Safety.green),
          row('review', Safety.yellow)
        ],
                protected: (path) => path.contains('protected'),
                reviewTile: (f) => Text(f.path),
                onConfirmed: (files) async {
                  calls.add(files);
                }))));
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.byWidgetPredicate((w) => w is FilledButton))
            .onPressed,
        isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review 1 · 9 B'));
    await tester.pumpAndSettle();
    expect(find.text('Review quarantine operation'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('Review 1 · 9 B'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm quarantine'));
    await tester.pumpAndSettle();
    expect(calls.single, [eligible]);
  });
}
