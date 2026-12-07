import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'year_end_1099_pdf.dart';

typedef NecDraftSnapshot = ({
  NecTaxParty? payer,
  Map<String, NecRecipientForm> recipients,
});

/// Owner-scoped tax drafts stay in device secure storage, outside report
/// preferences, SQLite backups, and all sync queues.
class YearEnd1099Drafts {
  const YearEnd1099Drafts({
    required this.businessId,
    required this.actorId,
    required this.year,
    required this.assertAuthorized,
  });

  final String businessId, actorId;
  final int year;
  final void Function() assertAuthorized;

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );

  String _key(String? id) =>
      'briskers_1099_draft_v1:${jsonEncode([businessId, actorId, year, id])}';

  Future<NecDraftSnapshot> load(Iterable<String> employeeIds) async {
    final payer = await _read(null);
    final recipients = <String, NecRecipientForm>{};
    for (final employee in employeeIds) {
      final saved = await _read(employee);
      if (saved == null || saved['party'] is! Map || saved['amount'] is! int) {
        continue;
      }
      final form = NecRecipientForm(
        party: _party(Map<String, dynamic>.from(saved['party'] as Map)),
        compensationCents: saved['amount'] as int,
        federalWithholdingCents: saved['federal'] as int?,
        stateWithholdingCents: saved['stateTax'] as int?,
        stateIncomeCents: saved['stateIncome'] as int?,
        payerStateNumber: saved['stateNumber'] as String? ?? '',
        accountNumber: saved['account'] as String? ?? '',
      );
      if (form.complete) recipients[employee] = form;
    }
    return (
      payer: payer == null ? null : _party(payer),
      recipients: recipients,
    );
  }

  Future<void> savePayer(NecTaxParty payer) => _save(null, _encodeParty(payer));

  Future<void> saveRecipient(String employeeId, NecRecipientForm form) =>
      _save(employeeId, {
        'party': _encodeParty(form.party),
        'amount': form.compensationCents,
        'federal': form.federalWithholdingCents,
        'stateTax': form.stateWithholdingCents,
        'stateIncome': form.stateIncomeCents,
        'stateNumber': form.payerStateNumber,
        'account': form.accountNumber,
      });

  Future<void> _save(String? id, Map<String, dynamic> value) async {
    assertAuthorized();
    await _storage.write(key: _key(id), value: jsonEncode(value));
    assertAuthorized();
  }

  Future<Map<String, dynamic>?> _read(String? id) async {
    assertAuthorized();
    final raw = await _storage.read(key: _key(id));
    assertAuthorized();
    if (raw == null) return null;
    try {
      final value = jsonDecode(raw);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  static Map<String, String> _encodeParty(NecTaxParty party) => {
    'name': party.name,
    'tin': party.tin,
    'street': party.street,
    'unit': party.unit,
    'city': party.city,
    'state': party.state,
    'postalCode': party.postalCode,
    'country': party.country,
    'phone': party.phone,
  };

  static NecTaxParty _party(Map<String, dynamic> value) => NecTaxParty(
    name: value['name'] as String? ?? '',
    tin: value['tin'] as String? ?? '',
    street: value['street'] as String? ?? '',
    unit: value['unit'] as String? ?? '',
    city: value['city'] as String? ?? '',
    state: value['state'] as String? ?? '',
    postalCode: value['postalCode'] as String? ?? '',
    country: value['country'] as String? ?? '',
    phone: value['phone'] as String? ?? '',
  );
}
