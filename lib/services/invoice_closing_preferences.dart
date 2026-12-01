import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

class InvoiceClosingPreferences {
  const InvoiceClosingPreferences(this.businessId);

  final String businessId;
  static final _changes = StreamController<String>.broadcast();

  Stream<String> get changes => _changes.stream.where((id) => id == businessId);

  String get _key =>
      'briskers_separate_invoice_payment_finalization_$businessId';

  Future<bool> load() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  Future<void> save(bool separateFinalization) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(_key, separateFinalization)) {
      throw StateError('Invoice closing preference could not be saved.');
    }
    _changes.add(businessId);
  }
}
