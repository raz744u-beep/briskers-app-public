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
      (name?.toString().trim().toLowerCase() ?? '').replaceAll(RegExp(r'\s+'), ' ');
  static const _nonPurchaseTypes = {'labor', 'labour', 'fee', 'service', 'discount', 'tax'};

  List<String> itemsFor(Map<String, dynamic> detail) {
    final lines = detail['lines'] ?? detail['items'];
    if (lines is! List) return const [];
    final names = <String, String>{};
    for (final line in lines.whereType<Map<String, dynamic>>()) {
      final name = line['name']?.toString().trim() ?? '';
      final key = _nameKey(name);
      final id = (line['item_id'] ?? line['catalog_item_id'])?.toString().trim() ?? '';
      final catalogItem = _byId[id] ?? _byName[key];
      final quantity = num.tryParse('${line['quantity']}');
      if (name.isEmpty ||
          (quantity != null && quantity <= 0) ||
          catalogItem?['expense_reminder'] == false ||
          isInvoiceLaborLine(line) ||
          RepairGroup.isGeneralCharge(line) ||
          _nonPurchaseTypes.contains(_nameKey(line['line_kind'])) ||
          _nonPurchaseTypes.contains(_nameKey(line['item_type'])) ||
          _nonPurchaseTypes.contains(_nameKey(catalogItem?['item_type'])) ||
          _routineOilItem.hasMatch(name) ||
          _brakeFlushService.hasMatch(name)) {
        continue;
      }
      names.putIfAbsent(key, () => name);
    }
    return names.values.toList();
  }
}
