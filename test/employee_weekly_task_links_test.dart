import 'package:briskers_app/screens/payroll/employee_work_review.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('weekly labor opens the matching tasks on a phone', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<String, dynamic> row(String label, String state, String date) => {
      'id': label,
      'description': label,
      'state': state,
      'work_start_date': date,
      'work_end_date': date,
      'estimated_minutes': 60,
    };

    Map<String, dynamic>? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => EmployeeWorkReview(
              week: DateTime(2026, 11, 30),
              employeeName: 'Sample Mechanic',
              rows: [
                row('Finished brakes', 'Done', '2026-11-30'),
                row('Inspect steering', 'In Progress', '2026-12-01'),
                row('Replace hose', 'Open', '2026-12-01'),
                row('Prior week work', 'Done', '2026-11-23'),
              ],
              jobs: const [],
              onWeekChanged: (_) {},
              onJob: (_) {},
              onTask: (task) {
                opened = task;
                Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(),
                      body: const Text('Task details'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    for (final (label, task) in [
      ('Completed', 'Finished brakes'),
      ('In Progress', 'Inspect steering'),
      ('Not Started', 'Replace hose'),
    ]) {
      final tile = find.text('$label\n1.00 hrs');
      await tester.scrollUntilVisible(tile, 200);
      final text = tester.widget<Text>(tile);
      final labelSpan =
          (text.textSpan! as TextSpan).children!.first as TextSpan;
      expect(labelSpan.style?.decoration, TextDecoration.underline);
      expect(labelSpan.style?.decorationColor, text.style?.color);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      final modal = find.byType(AlertDialog);
      expect(
        find.descendant(of: modal, matching: find.text('$label tasks')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: modal, matching: find.byType(ListTile)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: modal, matching: find.text('Prior week work')),
        findsNothing,
      );
      await tester.tap(find.descendant(of: modal, matching: find.text(task)));
      await tester.pumpAndSettle();
      expect(opened?['description'], task);
      expect(find.text('Task details'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: modal, matching: find.text('$label tasks')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: modal, matching: find.text(task)),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });
}
