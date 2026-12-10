import 'package:drift/drift.dart';

import '../core/document_presentation.dart';
import '../local/briskers_local_database.dart';
import 'local_job_work_date.dart';
import 'local_task_schedule.dart';

/// Tracks an owner's uncollectible balance separately from payments and costs.
class LocalInvoiceWriteOff {
  const LocalInvoiceWriteOff(this.db);

  final BriskersLocalDatabase db;

  Future<void> prepare() => db.customStatement('''
    CREATE TABLE IF NOT EXISTS local_invoice_write_offs_v1 (
      business_id TEXT NOT NULL, invoice_id TEXT NOT NULL,
      amount_cents INTEGER NOT NULL, invoice_total_cents INTEGER NOT NULL,
      written_at TEXT NOT NULL, written_date TEXT NOT NULL, restored_at TEXT,
      PRIMARY KEY (business_id, invoice_id, written_at)
    )
  ''');

  static bool _closed(Map<String, dynamic> detail) {
    final date = detail['closed_at']?.toString() ?? '';
    final status = detail['status']?.toString().toLowerCase();
    return DocumentPresentation(detail).isInvoice &&
        !const {'void', 'voided', 'cancelled', 'canceled', 'deleted'}.contains(status) &&
        (status == 'closed' ||
         detail['display_status_code']?.toString().toLowerCase() == 'closed' ||
         DateTime.tryParse(date) != null);
  }

  static int? eligibleBalance(Map<String, dynamic> detail) {
    final financial = DocumentPresentation(detail);
    if (!_closed(detail) || financial.pendingCents != 0) return null;
    final balance = financial.balanceDueCents;
    return balance != null && balance > 0 ? balance : null;
  }

  Future<void> set(
    String business,
    Map<String, dynamic> detail, {
    required bool isOwner,
    required bool restore,
  }) async {
    final id = detail['id']?.toString() ?? '';
    if (!isOwner || business.isEmpty || id.isEmpty ||
        (detail['business_id'] != null && detail['business_id'] != business)) {
      throw StateError('Owner access is required.');
    }
    await prepare();
    await db.transaction(() async {
      final now = DateTime.now().toUtc().toIso8601String();
      if (restore) {
        await db.customStatement(
          'UPDATE local_invoice_write_offs_v1 SET restored_at=? '
          'WHERE business_id=? AND invoice_id=? AND restored_at IS NULL',
          [now, business, id],
        );
        return;
      }
      final amount = eligibleBalance(detail);
      if (amount == null) {
        throw StateError('Verify the closed invoice and its remaining balance first.');
      }
      await db.customStatement(
        'INSERT INTO local_invoice_write_offs_v1 '
        '(business_id,invoice_id,amount_cents,invoice_total_cents,written_at,written_date) '
        'SELECT ?,?,?,?,?,? WHERE NOT EXISTS (SELECT 1 FROM local_invoice_write_offs_v1 '
        'WHERE business_id=? AND invoice_id=? AND restored_at IS NULL)',
        [business, id, amount, DocumentPresentation(detail).totalCents, now,
          LocalTaskSchedule.day(LocalJobWorkDate.today()), business, id],
      );
    });
  }

  Future<void> project(String business, Iterable<Map<String, dynamic>> invoices) async {
    final byId = {for (final doc in invoices) doc['id']: doc};
    if (byId.isEmpty) return;
    final exists = await db.customSelect(
      "SELECT name FROM sqlite_master WHERE type='table' AND name='local_invoice_write_offs_v1'",
    ).getSingleOrNull();
    if (exists == null) return;
    final rows = await db.customSelect(
      'SELECT invoice_id,amount_cents,invoice_total_cents,written_date '
      'FROM local_invoice_write_offs_v1 WHERE business_id=? AND restored_at IS NULL',
      variables: [Variable(business)],
    ).get();
    for (final row in rows) {
      final invoice = byId[row.read<String>('invoice_id')];
      if (invoice == null) continue;
      final financial = DocumentPresentation(invoice);
      if (financial.isVoid || financial.requiresReconciliation || !_closed(invoice) ||
          financial.totalCents != row.read<int>('invoice_total_cents')) {
        continue;
      }
      invoice['_uncollectible_cents'] = row.read<int>('amount_cents');
      invoice['_uncollectible_date'] = row.read<String>('written_date');
    }
  }
}
