import 'package:briskers_app/widgets/website_request_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('banner stays above routes and can be opened or dismissed', (tester) async {
    addTearDown(() => WebsiteRequestBanner.action.value = null);
    final navigator = GlobalKey<NavigatorState>();
    var opened = false;
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      builder: (_, child) => WebsiteRequestBanner(child: child!),
      home: const Scaffold(body: Text('Home screen')),
    ));
    WebsiteRequestBanner.action.value = () => opened = true;
    await tester.pumpAndSettle();
    expect(find.text('New website request'), findsOneWidget);
    navigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Invoice screen')),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Invoice screen'), findsOneWidget);
    await tester.tap(find.text('View request'));
    expect(opened, isTrue);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('New website request'), findsNothing);
  });
}
