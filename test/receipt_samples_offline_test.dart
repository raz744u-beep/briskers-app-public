import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/screens/settings/receipt_training_samples_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'Force Offline displays saved sample names without upload actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({
        'briskers_connection_mode': 'offline',
        'receipt_training_samples_shop':
            '[{"filename":"sample.jpg","vendor_name":"Example vendor"}]',
      });
      final mode = BriskersConnectionModeController.instance;
      await mode.initialize();
      addTearDown(() => mode.setMode(BriskersConnectionMode.auto));
      await tester.pumpWidget(
        const MaterialApp(
          home: ReceiptTrainingSamplesScreen(businessId: 'shop'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('sample.jpg'), findsOneWidget);
      expect(find.text('Add sample'), findsNothing);
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
