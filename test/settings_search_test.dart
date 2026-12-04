import 'package:briskers_app/screens/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'Settings search finds matching entries and respects owner visibility',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});

      Widget screen(String role) => MaterialApp(
        key: ValueKey(role),
        home: SettingsScreen(
          businessId: 'shop',
          businessName: 'Test Shop',
          roleCode: role,
        ),
      );
      await tester.pumpWidget(screen('owner'));
      final search = find.byType(SearchBar);
      await tester.enterText(search, 'page colors');
      await tester.pumpAndSettle();
      expect(find.text('Navigation'), findsOneWidget);
      expect(find.text('Email templates'), findsNothing);

      await tester.enterText(search, 'offline mode');
      await tester.pumpAndSettle();
      expect(find.text('Connection Mode'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear settings search'));
      await tester.pumpAndSettle();
      expect(find.text('Navigation'), findsOneWidget);

      await tester.pumpWidget(screen('office'));
      await tester.enterText(search, 'page colors');
      await tester.pumpAndSettle();
      expect(find.text('Navigation'), findsNothing);
      expect(find.text('No matching settings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
