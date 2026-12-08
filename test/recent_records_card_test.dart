import 'package:briskers_app/core/briskers_colors.dart';
import 'package:briskers_app/services/local_recent_records.dart';
import 'package:briskers_app/widgets/briskers_section_card.dart';
import 'package:briskers_app/widgets/recent_records_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const entries=<RecentRecord>[
  (kind:RecentRecordKind.invoice,id:'invoice-6360',label:'#6360 · Tyra Legard'),
  (kind:RecentRecordKind.invoice,id:'invoice-6379',label:'#6379 · Glenda Allen'),
  (kind:RecentRecordKind.invoice,id:'invoice-6380',label:'#6380 · Glenn Smith'),
  (kind:RecentRecordKind.estimate,id:'estimate-1995',label:'#E-1995 · Tyra Legard'),
  (kind:RecentRecordKind.customer,id:'customer-tyra',label:'Tyra Legard'),
  (kind:RecentRecordKind.invoice,id:'invoice-6359',label:'#6359 · Gloria Johnson'),
  (kind:RecentRecordKind.job,id:'job-40',label:'J-40 · Gloria Johnson'),
  (kind:RecentRecordKind.customer,id:'customer-glenn',label:'Glenn Smith'),
];

void main() {
  testWidgets('expansion scrolls records into view and collapse restores Home', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            height: 400,
            child: ListView(
              controller: controller,
              children: [
                const SizedBox(height: 420),
                RecentRecordsCard(
                  records: entries,
                  onOpen: (_) {},
                  onClear: () {},
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    ));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final originalOffset = controller.offset;
    final title = find.text('Recently Viewed');
    final originalY = tester.getCenter(title).dy;

    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(originalOffset));
    expect(tester.getCenter(title).dy, lessThan(originalY));
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(originalOffset, 1));
    expect(find.text('Invoice #6360'), findsNothing);
  });

  for (final tileHeight in [650.0, 96.0, 0.0]) {
    testWidgets('recently viewed restores Home scroll with $tileHeight above it', (tester) async {
      tester.view.physicalSize = const Size(393, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: scroll,
            padding: EdgeInsets.zero,
            children: [
              SizedBox(height: tileHeight),
              RecentRecordsCard(records: entries, onOpen: (_) {}, onClear: () {}),
              const SizedBox(height: 480),
            ],
          ),
        ),
      ));

      final initialOffset = tileHeight > 480 ? 300.0 : 0.0;
      scroll.jumpTo(initialOffset);
      await tester.pumpAndSettle();
      final header = find.text('Recently Viewed');
      final card = find.byType(BriskersSectionCard);
      final initialTop = tester.getTopLeft(card).dy;
      await tester.tap(header);
      await tester.pumpAndSettle();

      final viewportTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(tester.getTopLeft(card).dy, closeTo(viewportTop, 1));
      expect(find.text('Invoice #6360').hitTestable(), findsOneWidget);

      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(scroll.offset, closeTo(initialOffset, 1));
      expect(tester.getTopLeft(card).dy, closeTo(initialTop, 1));
      expect(find.text('Invoice #6360'), findsNothing);
    });
  }

  for(final config in [(393.0,1.0),(320.0,1.8)]) {
    testWidgets('branded recent records preserve identity, order and clear action at ${config.$1} scale ${config.$2}',(tester) async {
      tester.view.physicalSize=Size(config.$1,2400);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final opened=<RecentRecord>[];
      var cleared=0;
      await tester.pumpWidget(MaterialApp(theme:ThemeData(colorSchemeSeed:Colors.purple),
        home:MediaQuery(data:MediaQueryData(size:Size(config.$1,2400),textScaler:TextScaler.linear(config.$2)),
          child:Scaffold(body:SingleChildScrollView(child:RecentRecordsCard(
            records:entries,onOpen:opened.add,onClear:(){cleared++;},
          ))))));
      expect(find.text('Recently Viewed'),findsOneWidget);
      expect(find.byType(BriskersSectionCard),findsOneWidget);
      expect(tester.widget<Card>(find.byType(Card)).color,BriskersColors.surface);
      expect(find.text('Invoice #6360'),findsNothing);
      expect(find.byIcon(Icons.expand_more),findsOneWidget);
      expect(tester.getRect(find.byIcon(Icons.expand_more)).right,
        lessThanOrEqualTo(config.$1 - 12));
      final title=find.text('Recently Viewed');
      final clear=find.text('Clear History');
      expect(tester.getCenter(title).dy,closeTo(tester.getCenter(clear).dy,2));
      expect(tester.getSize(find.byType(BriskersSectionCard)).height,lessThan(80));
      await tester.tap(clear);
      await tester.pump();
      expect(cleared,1);
      expect(find.text('Invoice #6360'),findsNothing,
        reason:'Clear History must not also expand the header');
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pump();
      expect(find.text('Invoice #6360'),findsOneWidget);
      expect(find.text('Estimate E-1995'),findsOneWidget);
      expect(find.text('Job J-40'),findsOneWidget);
      final receipts=tester.widgetList<Icon>(find.byIcon(Icons.receipt_long_outlined));
      expect(receipts.every((icon)=>icon.color==BriskersColors.invoices),isTrue);
      expect(tester.widget<Icon>(find.byIcon(Icons.description_outlined)).color,BriskersColors.estimates);
      expect(tester.widget<Icon>(find.byIcon(Icons.build_outlined)).color,BriskersColors.jobs);
      double prior=-1;
      for(final entry in entries) {
        final row=find.byKey(ValueKey('recent-${entry.kind.name}-${entry.id}'));
        final top=tester.getTopLeft(row).dy;
        expect(top,greaterThan(prior)); prior=top;
        await tester.tap(row);
      }
      expect(opened,entries);
      await tester.tap(find.text('Clear History'));
      expect(cleared,2);
      expect(find.byIcon(Icons.expand_less),findsOneWidget);
      await tester.tap(find.text('Recently Viewed'));
      await tester.pump();
      expect(find.text('Invoice #6360'),findsNothing);
      expect(find.byIcon(Icons.expand_more),findsOneWidget);
      expect(entries.length,8,reason:'The view must not modify business records or history itself');
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('Owner history uses the gradient and dark gray clear link', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var cleared = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RecentRecordsCard(
          records: entries,
          onOpen: (_) {},
          onClear: () => cleared = true,
          neutralHeader: true,
        ),
      ),
    ));

    final header = tester.widget<Ink>(
      find.descendant(
        of: find.byType(BriskersSectionCard),
        matching: find.byType(Ink),
      ),
    );
    final gradient = (header.decoration as BoxDecoration).gradient;
    expect(gradient, BriskersColors.ownerRecentHeader);
    final clear = find.widgetWithText(TextButton, 'Clear History');
    final color = tester.widget<TextButton>(clear).style?.foregroundColor;
    expect(color?.resolve({}), BriskersColors.ownerDashboardLink);
    expect(tester.getRect(clear).right, lessThan(360));
    await tester.tap(clear);
    expect(cleared, isTrue);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty history has branded empty state; malformed old labels never expose internal IDs',(tester) async {
    Widget page(List<RecentRecord> records)=>MaterialApp(home:Scaffold(body:RecentRecordsCard(
      records:records,onOpen:(_){},onClear:(){fail('Empty history cannot be cleared');},
    )));
    await tester.pumpWidget(page(const []));
    expect(find.text('No records viewed yet.'),findsNothing);
    await tester.tap(find.text('Recently Viewed'));
    await tester.pump();
    expect(find.text('No records viewed yet.'),findsOneWidget);
    expect(find.text('Clear History'),findsNothing);
    await tester.pumpWidget(page(const [
      (kind:RecentRecordKind.estimate,id:'same-record',label:'#E-EST-internal-id · Tyra Legard'),
    ]));
    expect(find.text('Estimate'),findsOneWidget);
    expect(find.textContaining('E-EST'),findsNothing);
    expect(find.text('Tyra Legard'),findsOneWidget);
    await tester.pumpWidget(page(const [
      (kind:RecentRecordKind.invoice,id:'historical',label:'#INV-2019-A · Saved Customer'),
    ]));
    expect(find.text('#INV-2019-A · Saved Customer'),findsOneWidget);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
