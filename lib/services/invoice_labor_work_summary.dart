import 'dart:async';
import 'dart:io';

// Owner-approved start of the current payroll workflow, in shop-local time.
const invoicePayrollCutover = '2026-11-09';

String _descriptionKey(String value) =>
    value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

bool isInvoiceLaborLine(Map line) {
  for (final key in ['line_kind', 'item_type', 'type', 'category']) {
    final value = line[key]?.toString().trim().toLowerCase();
    if (value == 'labor' || value == 'labour') return true;
    // Imported and locally-created invoices sometimes persist a Labor
    // named row with the generic 'item' discriminator. Do not return
    // false until checking its explicit display name below.
    if (value == 'part' || value == 'parts' || value == 'discount') {
      return false;
    }
  }
  // Verified invoice #6345 fixture: line_kind='item', name='Labor',
  // description contains work text. Match the exact item name, never
  // guess from price or a free-form description.
  final name = line['name']?.toString().trim().toLowerCase();
  return name == 'labor' || name == 'labour';
}

/// Only labor description text is copied. Quantities, rates, tax and totals
/// never participate, so the Work Performed draft contains no billing fields.
String invoiceLaborWorkSummary(Map<String, dynamic> invoice) =>
    invoiceLaborDescriptions(invoice).join('\n');

List<String> invoiceLaborDescriptions(Map<String, dynamic> invoice) {
  if (invoice['kind'] != 'invoice') return const [];
  // Online document detail and the offline snapshot may use different
  // collection/type keys. Never infer labor from a price or description.
  final lines = invoice['lines'] is List
      ? invoice['lines']
      : invoice['items'];
  if (lines is! List) return const [];
  final seen = <String>{};
  return lines
      .whereType<Map>()
      .where(isInvoiceLaborLine)
      .map((line) {
        final description = line['description']?.toString().trim() ?? '';
        return description.isNotEmpty
            ? description
            : line['name']?.toString().trim() ?? '';
      })
      .where((text) => text.isNotEmpty && seen.add(_descriptionKey(text)))
      .toList();
}

/// Keep the manual text intact, appending only description lines not present.
String appendInvoiceLaborWorkSummary(String existing, String invoiceLabor) {
  final current = existing.trim();
  final seen = current.split('\n').map(_descriptionKey).toSet();
  final additions = invoiceLabor
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty && seen.add(_descriptionKey(line)))
      .toList();
  return [if (current.isNotEmpty) current, ...additions].join('\n');
}

/// Auto mode may use a known local snapshot after transport failure only.
/// Authentication/authorization/RPC errors must never become cached access.
Future<T> readInvoiceLaborSource<T>({
  required Future<T> Function() onlineRead,
  required Future<T> Function() cachedRead,
  bool forceOffline = false,
  bool forceOnline = false,
}) async {
  if (forceOffline) return cachedRead();
  try {
    return await onlineRead();
  } on SocketException {
    if (forceOnline) rethrow;
    return cachedRead();
  } on TimeoutException {
    if (forceOnline) rethrow;
    return cachedRead();
  }
}
