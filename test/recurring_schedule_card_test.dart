import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/screens/settings/recurring_schedule_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const template = <String, dynamic>{
    'counterparty': 'Uniform service',
    'amount_minor': 9549,
    'frequency': 'weekly',
    'interval_count': 1,
    'next_date': '2026-12-09',
    'is_repeating': true,
    '_state': 'pending',
  };
  const rule = {...template, 'direction': 'expense'};

  testWidgets(
    'each schedule starts collapsed and displays five entries at a time',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final history = [
        for (var i = 0; i < 7; i++)
          {
            'date': '2026-11-${30 - i}',
            'amount_minor': 9549,
            'direction': 'expense',
            '_state': 'pending',
          },
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                RecurringScheduleCard(rule: rule, history: history),
                RecurringScheduleCard(
                  rule: {...rule, 'counterparty': 'Software subscription'},
                  history: [
                    {...history.first, 'date': '2026-10-21'},
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      final seven = find.text('History · 7 expenses');
      expect(seven, findsOneWidget);
      expect(find.text('History · 1 expense'), findsOneWidget);
      expect(find.text('Nov 30, 2026'), findsNothing);
      expect(find.text('Show more'), findsNothing);

      await tester.tap(seven);
      await tester.pumpAndSettle();
      expect(find.text('Nov 30, 2026'), findsOneWidget);
      expect(find.text('Nov 26, 2026'), findsOneWidget);
      expect(find.text('Nov 25, 2026'), findsNothing);
      expect(find.text('Oct 21, 2026'), findsNothing);

      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      expect(find.text('Nov 24, 2026'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);

      await tester.tap(seven);
      await tester.pumpAndSettle();
      expect(find.text('Nov 30, 2026'), findsNothing);
      expect(find.text('History · 7 expenses'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('stopping a schedule requires confirmation', (tester) async {
    var stopped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecurringScheduleCard(
            rule: rule,
            history: const [],
            onStop: () => stopped++,
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.event_repeat_outlined), findsOneWidget);
    final stop = find.byTooltip('Stop repeating Uniform service');
    await tester.tap(stop);
    await tester.pumpAndSettle();
    expect(find.text('Stop repeating?'), findsOneWidget);
    expect(stopped, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(stopped, 0);
    await tester.tap(stop);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop repeating'));
    await tester.pumpAndSettle();
    expect(stopped, 1);
  });

  testWidgets('income uses the approved green amount color', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: RecurringScheduleCard(
            rule: {...template, 'direction': 'income'},
            history: [],
          ),
        ),
      ),
    );
    final amount = tester.widget<Text>(find.text(r'$95.49'));
    expect(amount.style?.color, BriskersColors.tabGreen);
  });
}
