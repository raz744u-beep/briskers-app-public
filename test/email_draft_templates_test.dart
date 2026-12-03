import 'package:briskers_app/services/email_draft_templates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('appointment wording is saved separately for each shop', () async {
    SharedPreferences.setMockInitialValues({});
    const template = EmailDraftTemplates(
      subject: 'Your visit',
      body: 'See you at {appointmentDateTime}.',
    );
    await template.save('shop-a', appointment: true);

    expect(
      (await EmailDraftTemplates.load('shop-a', appointment: true)).body,
      template.body,
    );
    expect(
      (await EmailDraftTemplates.load('shop-a')).body,
      EmailDraftTemplates.defaultBody,
    );
    expect(
      (await EmailDraftTemplates.load('shop-b', appointment: true)).body,
      EmailDraftTemplates.appointmentBody,
    );
  });
}
