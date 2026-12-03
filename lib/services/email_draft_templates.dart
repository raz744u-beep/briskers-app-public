import 'package:shared_preferences/shared_preferences.dart';

/// Local business-scoped Gmail draft templates. The Gmail compose screen
/// remains editable; this only controls the initial draft content.
class EmailDraftTemplates {
  const EmailDraftTemplates({required this.subject, required this.body});

  static const defaultSubject =
      '{type} #{number} - Briskers Foreign Car Repair';
  static const defaultBody =
      'Please find the attached {typeLower} from Briskers Foreign Car Repair.';

  static const appointmentSubject = 'Briskers appointment confirmation';
  static const appointmentBody =
      'Your appointment at Briskers Foreign Car Repair is scheduled for '
      '{appointmentDateTime} Central Time.\n\n'
      '1400 Stumpf Blvd, Gretna, LA 70053\n'
      'Call (985) 250-0248 if you need to make a change.';

  final String subject;
  final String body;

  static String _key(String businessId, String suffix) =>
      'email_draft_template.$businessId.$suffix';

  static Future<EmailDraftTemplates> load(String businessId, {bool appointment = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = appointment ? 'appointment.' : '';
    return EmailDraftTemplates(
      subject: prefs.getString(_key(businessId, '${prefix}subject')) ??
          (appointment ? appointmentSubject : defaultSubject),
      body: prefs.getString(_key(businessId, '${prefix}body')) ??
          (appointment ? appointmentBody : defaultBody),
    );
  }

  Future<void> save(String businessId, {bool appointment = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = appointment ? 'appointment.' : '';
    await prefs.setString(_key(businessId, '${prefix}subject'), subject);
    await prefs.setString(_key(businessId, '${prefix}body'), body);
  }

  String render(String template, {required bool estimate, required String number}) {
    final kind = estimate ? 'Estimate' : 'Invoice';
    return template
        .replaceAll('{type}', kind)
        .replaceAll('{typeLower}', kind.toLowerCase())
        .replaceAll('{number}', number);
  }
}
