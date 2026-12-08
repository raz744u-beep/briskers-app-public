import 'package:shared_preferences/shared_preferences.dart';

import '../core/document_presentation.dart';
import 'local_catalog_repository.dart';
import 'local_document_detail_cache.dart';
import 'local_financial_cache.dart';
import 'local_job_work_date.dart';
import '../core/repair_group.dart';
import 'invoice_labor_work_summary.dart';

final _routineOilItem = RegExp(
  r'\b(oil\s+(change|service|filter)|engine\s+oil|motor\s+oil|'
  r'lube\s+(oil|service)|(?:full\s+)?synthetic\s+oil|'
  r'conventional\s+oil|\d{1,2}w[\s-]?\d{2})\b',
  caseSensitive: false,
);
final _brakeFlushService = RegExp(
  r'^brake\s+(?:fluid\s+)?(?:flush|bleed)(?:\s+labor)?$',
  caseSensitive: false,
);

class MissingInvoiceExpenseItemRules {
  MissingInvoiceExpenseItemRules(Iterable<Map<String, dynamic>> catalog) {
    final ambiguousNames = <String>{};
    for (final item in catalog) {
      final id = item['id']?.toString() ?? '';
      final name = _nameKey(item['name']);
      if (id.isNotEmpty) _byId[id] = item;
      if (name.isEmpty || ambiguousNames.contains(name)) continue;
      if (_byName.containsKey(name)) {
        _byName.remove(name);
        ambiguousNames.add(name);
      } else {
        _byName[name] = item;
      }
    }
  }

  final _byId = <String, Map<String, dynamic>>{};
  final _byName = <String, Map<String, dynamic>>{};
  static String _nameKey(Object? name) =>
      (name?.toString().trim().toLowerCase() ?? '').replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
  static const _nonPurchaseTypes = {'labor', 'labour', 'discount', 'tax'};
  static const _legacyServiceTypes = {'fee', 'service'};

  List<String> itemsFor(Map<String, dynamic> detail) {
    final lines = detail['lines'] ?? detail['items'];
    if (lines is! List) return const [];
    final names = <String, String>{};
    for (final line in lines.whereType<Map<String, dynamic>>()) {
      final name = line['name']?.toString().trim() ?? '';
      final key = _nameKey(name);
      final id =
          (line['item_id'] ?? line['catalog_item_id'])?.toString().trim() ?? '';
      final catalogItem = _byId[id] ?? _byName[key];
      final quantity = num.tryParse('${line['quantity']}');
      final kind = _nameKey(line['line_kind']);
      final itemType = _nameKey(line['item_type']);
      // A catalog service may include parts or supplies. Its saved checkbox
      // decides whether to suggest it. Legacy service names still use the
      // existing filters until a unique catalog item can be identified.
      final legacyService =
          catalogItem == null &&
          (_legacyServiceTypes.contains(kind) ||
              _legacyServiceTypes.contains(itemType) ||
              _routineOilItem.hasMatch(name) ||
              _brakeFlushService.hasMatch(name));
      if (name.isEmpty ||
          (quantity != null && quantity <= 0) ||
          catalogItem?['expense_reminder'] == false ||
          isInvoiceLaborLine(line) ||
          RepairGroup.isGeneralCharge(line) ||
          _nonPurchaseTypes.contains(kind) ||
          _nonPurchaseTypes.contains(itemType) ||
          _nonPurchaseTypes.contains(_nameKey(catalogItem?['item_type'])) ||
          legacyService) {
        continue;
      }
      names.putIfAbsent(key, () => name);
    }
    return names.values.toList();
  }
}

class SavedMissingExpenseReview {
  const SavedMissingExpenseReview(this.details);

  final LocalDocumentDetailCache details;
  static const defaultRange = '30d';

  static String dismissKey(String businessId) =>
      'missing_invoice_expense_dismissed_v1:$businessId';

  static bool needsExpense(
    Map<String, dynamic> row,
    SavedInvoiceExpenseIndex index,
  ) =>
      !DocumentPresentation(row).isVoid &&
      !index.documentIds.contains(row['id']) &&
      !index.jobIds.contains(row['job_id']);

  static bool inRange(Map<String, dynamic> row, String range, DateTime today) {
    if (range == 'all') return true;
    final date = DateTime.tryParse(row['document_date']?.toString() ?? '');
    if (date == null) return false;
    final year = int.tryParse(range);
    if (year != null) return date.year == year;
    final days = switch (range) {
      '60d' => 60,
      '90d' => 90,
      _ => 30,
    };
    final firstDay = DateTime(today.year, today.month, today.day + 1 - days);
    final invoiceDay = DateTime(date.year, date.month, date.day);
    return !invoiceDay.isBefore(firstDay) && !invoiceDay.isAfter(today);
  }

  Future<({Map<String, List<String>> items, Set<String> dismissed})> load(
    String businessId,
    Iterable<Map<String, dynamic>> rows,
    SavedInvoiceExpenseIndex index,
    String range,
  ) async {
    final today = LocalJobWorkDate.today();
    final prefs = await SharedPreferences.getInstance();
    final dismissed = (prefs.getStringList(dismissKey(businessId)) ?? [])
        .toSet();
    final previews = await details.documentPreviews(
      businessId,
      rows
          .where(
            (row) => needsExpense(row, index) && inRange(row, range, today),
          )
          .map((row) => row['id']?.toString() ?? '')
          .where((id) => !dismissed.contains(id)),
      kind: 'invoice',
    );
    final rules = MissingInvoiceExpenseItemRules(
      await LocalCatalogRepository().items(businessId),
    );
    return (
      items: previews.map((id, detail) => MapEntry(id, rules.itemsFor(detail))),
      dismissed: dismissed,
    );
  }
}
