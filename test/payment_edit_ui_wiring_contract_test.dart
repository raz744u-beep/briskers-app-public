import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pending-sync receipts open same-ID edit; never use legacy write API', () {
    final code = File('lib/screens/jobs/job_document_screen.dart')
        .readAsStringSync();
    final menuStart = code.indexOf('Future<void> _showPaymentContextMenu(');
    final editStart = code.indexOf('Future<void> _editPayment(', menuStart);
    final deleteStart = code.indexOf('Future<void> _deletePayment(', editStart);
    expect(menuStart, greaterThan(0));
    expect(editStart, greaterThan(menuStart));
    expect(deleteStart, greaterThan(editStart));

    final menu = code.substring(menuStart, editStart);
    final edit = code.substring(editStart, deleteStart);
    expect(menu, isNot(contains("payment['pending_sync'] == true ||")));
    expect(menu, contains('await _editPayment(payment)'));
    expect(menu, contains('final canRemove = widget.isOwner;'));
    expect(menu, contains('if (canRemove)'));
    expect(menu, isNot(contains('BriskersConnectionModeController.instance.forceOffline')));
    expect(menu, contains("'edit'"));
    expect(menu, contains("'remove'"));
    expect(edit, contains("payment['_local_pending_payment'] == true"));
    expect(edit, contains("payment['_local_pending_edit'] == true"));
    expect(edit, contains('editNeverSubmittedPayment('));
    expect(edit, contains('queueServerPendingEdit('));
    expect(edit, contains('originalAmountCents:'));
    expect(edit, contains('originalEnteredAt:'));
    expect(edit, contains('expectedRowVersion: version'));
    expect(edit, contains('updatePendingInvoicePaymentV2('));
    expect(edit, isNot(contains('updatePendingInvoicePayment(')));
    expect(edit, contains('initialPaymentDate: initialDate'));
    expect(edit, contains('editDate: true'));
  });

  test('pending corrections prevent finalizing an invoice', () {
    final code = File('lib/services/invoice_finalization_guard.dart')
        .readAsStringSync();
    expect(code, contains("'invoice_pending_payment_edit'"));
    expect(code, contains("'invoice_pending_payment_delete'"));
    expect(code, contains("'invoice_payment_received'"));
  });

  test('date editing is present and displayed as calendar date', () {
    final code = File('lib/screens/jobs/job_document_screen.dart')
        .readAsStringSync();
    expect(code, contains('Future<void> _pickPaymentDate() async'));
    expect(code, contains('Payment date:'));
    expect(code, contains("_paymentDate(payment['payment_date'] ?? payment['entered_at'])"));
  });
  test('pending payment offers visible edit action and role-safe owner remove', () {
    final code=File('lib/screens/jobs/job_document_screen.dart')
        .readAsStringSync();
    final start=code.indexOf('Widget _paymentTab(');
    final end=code.indexOf('Widget _notesTab(',start);
    expect(start,greaterThan(0));
    expect(end,greaterThan(start));
    final tab=code.substring(start,end);
    expect(tab,contains('onTap: canOpenActions && !_busy && _canManageInvoiceExpenses'));
    expect(tab,contains('onLongPress: canOpenActions && !_busy && _canManageInvoiceExpenses'));
    expect(tab,contains("tooltip: widget.isOwner"));
    expect(tab,contains('Icons.edit_outlined'));
    final a=code.indexOf('Future<void> _deletePayment(');
    final b=code.indexOf('Future<Map<String, dynamic>?> _pickInvoiceCustomer(',a);
    final removal=code.substring(a,b);
    expect(removal,contains('if (!widget.isOwner'));
    expect(removal,contains('queuePendingDeletion('));
    expect(removal,contains('authorizeLocal(businessId)'));
    expect(removal,contains('localOnly: true'));
    expect(removal,contains('flushPendingDeletions(businessId)'));
    expect(removal,isNot(contains('showDialog')));
  });

  test('invoice detail dock owns the bottom inset exactly once', () {
    final code = File('lib/screens/jobs/job_document_screen.dart')
        .readAsStringSync();
    const footerStart = 'bottomNavigationBar: SafeArea(';
    final start = code.lastIndexOf(footerStart);
    expect(start, greaterThanOrEqualTo(0));
    final end = code.indexOf('class _DocumentTabsHeaderDelegate', start);
    expect(end, greaterThan(start));
    final dock = code.substring(start, end);
    expect(dock, contains('maintainBottomViewPadding: true'));
    expect(dock, contains('child: Column('));
    expect(dock, contains('widget.sharedBottomNavigationBar!'));
    expect(RegExp(r'\bSafeArea\(').allMatches(dock), hasLength(1));
    expect(dock, isNot(contains('bottom: MediaQuery.viewPaddingOf(context).bottom')));
  });

  test('unresolved invoice tax blocks payment finalization action', () {
    final code = File('lib/services/offline_invoice_finalization.dart').readAsStringSync();
    expect(code, contains('.verifySavedTaxCorrection(business, invoice, saved, action: action)'));
  });

}
