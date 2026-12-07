import '../core/repair_group.dart';
import 'invoice_labor_work_summary.dart';

final _routineOilItem = RegExp(
  r'\b(oil\s+(change|service|filter)|engine\s+oil|motor\s+oil|'
  r'lube\s+(oil|service)|(?:full\s+)?synthetic\s+oil|'
  r'conventional\s+oil|\d{1,2}w[\s-]?\d{2})\b',
  caseSensitive: false,
);

List<String> missingInvoiceExpenseItems(Map<String, dynamic> detail) {
  final lines = detail['lines'] ?? detail['items'];
  if (lines is! List) return const [];
  final names = <String, String>{};
  for (final line in lines.whereType<Map<String, dynamic>>()) {
    final name = line['name']?.toString().trim() ?? '';
    final kind = line['line_kind']?.toString().trim().toLowerCase();
    final itemType = line['item_type']?.toString().trim().toLowerCase();
    final quantity = num.tryParse('${line['quantity']}');
    if (name.isEmpty ||
        (quantity != null && quantity <= 0) ||
        isInvoiceLaborLine(line) ||
        RepairGroup.isGeneralCharge(line) ||
        const {'fee', 'service', 'discount', 'tax'}.contains(kind) ||
        const {'fee', 'service', 'discount', 'tax'}.contains(itemType) ||
        _routineOilItem.hasMatch(name)) {
      continue;
    }
    names.putIfAbsent(name.toLowerCase(), () => name);
  }
  return names.values.toList();
}
