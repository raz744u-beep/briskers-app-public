import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/customers/customers_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:briskers_app/widgets/stale_keyboard_inset_guard.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Widget scene(FocusNode focusNode) => MaterialApp(
    home: MediaQuery(
      data: const MediaQueryData(
        size: Size(400, 850),
        viewInsets: EdgeInsets.only(bottom: 290),
      ),
      child: StaleKeyboardInsetGuard(
        // Scaffold normally consumes the bottom keyboard inset before it
        // reaches Scaffold.body. Inspect the MediaQuery at Scaffold's input,
        // and measure the body viewport to prove that layout also recovers.
        child: Builder(builder: (viewportContext) => Scaffold(
          body: SizedBox(
            key: const ValueKey('guard-scaffold-body'),
            width: double.infinity,
            child: Column(children: [
              TextField(focusNode: focusNode),
              Text('bottom inset: ${MediaQuery.viewInsetsOf(viewportContext).bottom.toInt()}'),
            ]),
          ),
        )),
      ),
    ),
  );

  testWidgets('false IME inset is suppressed after keyboard focus leaves',
      (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(scene(focus));
    await tester.pumpAndSettle();
    expect(find.text('bottom inset: 0'), findsOneWidget);
    final fullHeight =
        tester.getSize(find.byKey(const ValueKey('guard-scaffold-body'))).height;

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(StaleKeyboardInsetGuard.editableTextHasFocus, isTrue);
    expect(find.text('bottom inset: 290'), findsOneWidget);
    final editingHeight =
        tester.getSize(find.byKey(const ValueKey('guard-scaffold-body'))).height;
    expect(editingHeight, lessThan(fullHeight));

    focus.unfocus();
    await tester.pumpAndSettle();
    expect(StaleKeyboardInsetGuard.editableTextHasFocus, isFalse);
    expect(find.text('bottom inset: 0'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('guard-scaffold-body'))).height,
      fullHeight,
    );
  });

  testWidgets('customer search can release a stale Android keyboard inset', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'briskers_connection_mode': 'offline',
    });
    final connection = BriskersConnectionModeController.instance;
    final previous = connection.mode;
    await connection.initialize();
    final db = BriskersLocalDatabase(NativeDatabase.memory());
    debugUseLocalDatabase(db);
    addTearDown(() async {
      debugUseLocalDatabase(null);
      await connection.setMode(previous);
      await db.close();
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(400, 850),
            viewInsets: EdgeInsets.only(bottom: 290),
          ),
          child: StaleKeyboardInsetGuard(
            child: Scaffold(
              body: CustomersScreen(businessId: 'shop', roleCode: 'owner'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byType(SearchBar);
    final screen = find.byType(CustomersScreen);
    final fullHeight = tester.getSize(screen).height;

    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.getSize(screen).height, lessThan(fullHeight));

    await tester.tap(find.byTooltip('Dismiss keyboard'));
    await tester.pumpAndSettle();
    expect(tester.getSize(screen).height, fullHeight);

    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(tester.getSize(screen).height, lessThan(fullHeight));

    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(tester.getSize(screen).height, fullHeight);
  });
}
