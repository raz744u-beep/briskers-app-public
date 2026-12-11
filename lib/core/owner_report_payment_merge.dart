import 'document_presentation.dart';
import 'owner_report_models.dart';

/// Read-only reconciliation using saved identities or a previously confirmed
/// Owner match. A suggested match by date is never applied on its own.
class OwnerReportPaymentMerge {
  static List<ReportRow> combine({
    required List<ReportRow> financial,
    required List<ReportRow> receipts,
    required List<ReportRow> invoices,
    Map<String, String> aliases = const {},
    Set<ReportPaymentMatch> confirmedMatches = const {},
    Map<String, Map<String, int>> closedReceiptCents = const {},
  }) {
    String? document(ReportRow r) {
      final id = (r['invoice_id'] ?? r['document_id'])?.toString();
      return aliases[id] ?? id;
    }

    const journalPrefix = 'invoice-payment:';
    bool isPaymentJournal(ReportRow row) =>
        row['sync_state'] == 'pending' &&
        (row['id']?.toString().startsWith(journalPrefix) ?? false) &&
        document(row) != null;

    Set<String> paymentKeys(ReportRow r, {bool receipt = false}) => {
      for (final key
          in receipt
              ? ['receipt_id', 'operation_id', 'server_payment_id']
              : [
                  'invoice_payment_id',
                  'payment_id',
                  'operation_id',
                  'client_operation_id',
                  'source_receipt_id',
                ])
        if ((r[key]?.toString() ?? '').isNotEmpty) r[key].toString(),
      if (!receipt &&
          isPaymentJournal(r) &&
          r['id'].toString().length > journalPrefix.length)
        r['id'].toString().substring(journalPrefix.length),
    };
    final rows = financial
        .map(
          (r) => <String, dynamic>{
            ...r,
            if (document(r) != null) 'document_id': document(r),
          },
        )
        .toList();
    final seenFinancialPayments = <String, ReportRow>{};
    for (final row in rows.where(
      (r) => r['direction'] == 'income' && !isPaymentJournal(r),
    )) {
      for (final key in paymentKeys(row)) {
        final identity = '${document(row)}:$key';
        final previous = seenFinancialPayments[identity];
        if (previous != null && previous['id'] != row['id']) {
          previous['_report_payment_review'] = true;
          row['_report_payment_review'] = true;
          previous['_report_payment_issue'] = 'duplicate_ledger_reference';
          row['_report_payment_issue'] = 'duplicate_ledger_reference';
        }
        seenFinancialPayments[identity] = row;
      }
    }
    final invoiceById = {for (final i in invoices) i['id'].toString(): i};
    final links = <String, Set<String>>{};
    for (final invoice in invoices) {
      for (final raw
          in (invoice['payments'] as List? ?? const []).whereType<Map>()) {
        final p = Map<String, dynamic>.from(raw);
        final transaction =
            (p['transaction_id'] ?? p['financial_transaction_id'])?.toString();
        if (transaction == null || transaction.isEmpty) continue;
        for (final key in [
          'id',
          'receipt_id',
          'operation_id',
          'client_operation_id',
          'server_payment_id',
        ]) {
          if (p[key] != null) {
            (links['${invoice['id']}:${p[key]}'] ??= {}).add(transaction);
          }
        }
      }
    }
    final unique = <ReportRow>[];
    final receiptByKey = <String, ReportRow>{};
    final receiptKeys = <ReportRow, Set<String>>{};
    final receiptTransactions = <ReportRow, Set<String>>{};
    for (final original in receipts) {
      final r = <String, dynamic>{
        ...original,
        'invoice_id': document(original),
      };
      final keys = paymentKeys(r, receipt: true);
      if (keys.isEmpty) continue;
      final transactionIds = {
        if (r['transaction_id']?.toString().isNotEmpty == true)
          r['transaction_id'].toString(),
        for (final key in keys) ...?links['${document(r)}:$key'],
      };
      final overlaps = keys
          .map((key) => receiptByKey['${document(r)}:$key'])
          .nonNulls
          .toSet();
      final previous = overlaps.firstOrNull;
      if (previous != null) {
        if (overlaps.length > 1) {
          for (final item in overlaps) {
            item['_report_payment_review'] = true;
            item['_report_payment_issue'] = 'conflicting_receipt_references';
          }
        }
        if (reportCents(previous['amount']) != reportCents(r['amount'])) {
          previous['_report_payment_review'] = true;
          previous['_report_payment_issue'] = 'conflicting_receipt_amount';
        }
        receiptKeys[previous]!.addAll(keys);
        receiptTransactions[previous]!.addAll(transactionIds);
        for (final key in keys) {
          receiptByKey['${document(r)}:$key'] = previous;
        }
        continue;
      }
      unique.add(r);
      receiptKeys[r] = keys;
      receiptTransactions[r] = transactionIds;
      for (final key in keys) {
        receiptByKey['${document(r)}:$key'] = r;
      }
    }
    final financialById = <String, List<ReportRow>>{};
    final financialByPayment = <String, List<ReportRow>>{};
    final financialByInvoice = <String, List<ReportRow>>{};
    for (final row in rows.where((r) => r['direction'] == 'income')) {
      (financialById[row['id'].toString()] ??= []).add(row);
      for (final key in paymentKeys(row)) {
        (financialByPayment[key] ??= []).add(row);
      }
      final doc = document(row);
      if (doc != null) {
        (financialByInvoice[doc] ??= []).add(row);
      }
    }
    final matched = <String, List<ReportRow>>{};
    final supplemental = <ReportRow>[];
    final supersededJournalRows = <ReportRow>{};
    for (final receipt in unique) {
      final keys = receiptKeys[receipt]!;
      final transactionIds = receiptTransactions[receipt]!;
      final candidates = <ReportRow>{
        for (final id in transactionIds) ...?financialById[id],
        for (final key in keys) ...?financialByPayment[key],
      };
      final matches = candidates
          .where(
            (f) =>
                !supersededJournalRows.contains(f) &&
                (document(f) == null || document(f) == document(receipt)),
          )
          .toList();
      final posted = matches.where((f) => !isPaymentJournal(f)).toList();
      final amount = reportCents(receipt['amount']);
      if (transactionIds.length <= 1 &&
          receipt['_report_payment_review'] != true &&
          posted.length == 1 &&
          amount != null &&
          matches
              .where(isPaymentJournal)
              .every((f) => reportCents(f['amount']) == amount) &&
          (matches.length == 1 ||
              reportCents(posted.single['amount']) == amount)) {
        supersededJournalRows.addAll(matches.where(isPaymentJournal));
        (matched[posted.single['id'].toString()] ??= []).add(receipt);
      } else if (matches.length == 1 && transactionIds.length <= 1) {
        (matched[matches.single['id'].toString()] ??= []).add(receipt);
      } else {
        final sameInvoice =
            financialByInvoice[document(receipt)] ?? const <ReportRow>[];
        final serverId =
            receipt['server_payment_id'] ??
            (receipt['receipt_state'] == 'posted'
                ? receipt['receipt_id']
                : null);
        final distinctServerPayments =
            serverId != null &&
            sameInvoice.every(
              (f) =>
                  f['invoice_payment_id'] != null &&
                  f['invoice_payment_id'] != serverId,
            );
        final issue =
            receipt['_report_payment_issue'] ??
            (matches.length > 1 || transactionIds.length > 1
                ? 'multiple_ledger_matches'
                : sameInvoice.isNotEmpty &&
                      !distinctServerPayments &&
                      receipt['_report_new_local_receipt'] != true
                ? 'missing_ledger_link'
                : null);
        supplemental.add({
          ...receipt,
          if (issue != null) ...{
            '_report_payment_review': true,
            '_report_payment_issue': issue,
            '_report_payment_candidates': [
              for (final row in (matches.isEmpty ? sameInvoice : matches))
                if (!supersededJournalRows.contains(row))
                  {
                    'id': row['id'],
                    'amount': row['amount'],
                    'transaction_date': row['transaction_date'],
                    'payment_id':
                        row['invoice_payment_id'] ?? row['payment_id'],
                  },
            ],
          },
        });
      }
    }
    // Compare both current records against the exact pair the Owner reviewed.
    // Any changed amount/date or stronger payment evidence invalidates the
    // old confirmation. Only the supplemental report copy is suppressed.
    final receiptCountByInvoiceDay = <(String?, DateTime?), int>{};
    for (final receipt in unique) {
      final key = (document(receipt), reportDate(receipt['transaction_date']));
      receiptCountByInvoiceDay.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
    final proposals = <ReportRow, ReportPaymentMatch>{};
    for (final receipt in supplemental) {
      if (receipt['_report_payment_issue'] != 'missing_ledger_link') continue;
      final invoiceId = document(receipt);
      final receiptId = receipt['receipt_id']?.toString();
      final date = reportDate(receipt['transaction_date']);
      final receiptCents = reportCents(receipt['amount']);
      final invoice = invoiceById[invoiceId];
      if (invoiceId == null || invoice == null) {
        receipt['_report_payment_match_blocker'] =
            'The linked invoice must be available on this device.';
        continue;
      }
      if (receiptId == null || receiptId.trim().isEmpty || date == null ||
          receiptCents == null || receiptCents <= 0) {
        receipt['_report_payment_match_blocker'] =
            'The saved receipt needs a valid reference, date and amount.';
        continue;
      }
      final sameDay = (financialByInvoice[invoiceId] ?? const <ReportRow>[])
          .where((row) => reportDate(row['transaction_date']) == date)
          .toList();
      if (sameDay.length != 1) {
        receipt['_report_payment_match_blocker'] = sameDay.isEmpty
            ? 'No saved income entry on this invoice has this payment date.'
            : 'More than one saved income entry on this invoice has this payment date.';
        continue;
      }
      final ledger = sameDay.single;
      final id = ledger['id']?.toString();
      final ledgerCents = reportCents(ledger['amount']);
      final hasReceiptId = ['invoice_payment_id', 'payment_id', 'source_receipt_id']
          .any((key) => ledger[key]?.toString().trim().isNotEmpty == true);
      if (id == null || id.trim().isEmpty || financialById[id]?.length != 1 ||
          ledgerCents == null || ledgerCents <= 0) {
        receipt['_report_payment_match_blocker'] =
            'The saved income entry needs a unique reference and valid amount.';
        continue;
      }
      if (hasReceiptId || matched.containsKey(id) ||
          supersededJournalRows.contains(ledger)) {
        receipt['_report_payment_match_blocker'] =
            'The saved income entry already has a payment reference or receipt link.';
        continue;
      }
      final syncState = ledger['sync_state']?.toString().trim().toLowerCase();
      if (ledger['_report_payment_review'] == true || reportVoided(ledger) ||
          const {'reversed', 'conflict', 'error', 'failed'}.contains(syncState)) {
        receipt['_report_payment_match_blocker'] =
            'The saved income entry is reversed, voided or needs its own review.';
        continue;
      }
      final closedReceipt = closedReceiptCents[invoiceId];
      final isFinalized = const {'local_finalized', 'posted'}.contains(receipt['receipt_state']) ||
          paymentKeys(receipt, receipt: true).any((key) => closedReceipt?[key] == receiptCents);
      // Legacy local income can survive under an older journal operation ID.
      // Let the Owner link it for reporting only when the invoice is closed,
      // the receipt is finalized, and no other receipt shares this date.
      if (id.startsWith(journalPrefix)) {
        final blocker = switch (id) {
          _ when id.length == journalPrefix.length =>
            'The older income entry has no saved operation reference.',
          _ when !isFinalized =>
            'This device has no finalization proof for this receipt.',
          _ when reportVoided(invoice) || !DocumentPresentation(invoice).isClosed =>
            'Briskers could not verify that this invoice is closed.',
          _ when receiptCountByInvoiceDay[(invoiceId, date)] != 1 =>
            'More than one receipt on this invoice has this payment date.',
          _ when (ledgerCents - receiptCents).abs() > ownerReportPaymentMatchToleranceCents =>
            'The receipt and older income entry differ by more than $ownerReportPaymentMatchToleranceCents cents.',
          _ => null,
        };
        if (blocker != null) {
          receipt['_report_payment_match_blocker'] = blocker;
          continue;
        }
      }
      if (const {'pending', 'pending_sync', 'queued'}.contains(syncState) &&
          !isFinalized) {
        receipt['_report_payment_match_blocker'] =
            'The income entry is pending and this device has no finalization proof for the receipt.';
        continue;
      }
      proposals[receipt] = (
        invoiceId: invoiceId,
        receiptId: receiptId,
        transactionId: id,
        date: date.toIso8601String().substring(0, 10),
        receiptCents: receiptCents,
        ledgerCents: ledgerCents,
      );
    }
    final confirmedByLedger = <String, ReportPaymentMatch>{
      for (final match in proposals.values)
        if (confirmedMatches.contains(match)) match.transactionId: match,
    };

    ReportRow decorate(ReportRow f, ReportRow receipt) {
      final id = document(receipt);
      final doc = invoiceById[id];
      return {
        ...f,
        'document_id': id,
        'document_number':
            doc?['document_number'] ??
            receipt['document_number'] ??
            f['document_number'],
        'counterparty':
            doc?['customer_name'] ??
            receipt['customer_name'] ??
            f['counterparty'],
        '_report_receipt_id': receipt['receipt_id'],
        '_report_receipt_state': receipt['receipt_state'],
        '_report_receipt_operation': receipt['operation_id'],
        '_report_payment_method': receipt['payment_method'],
        if (receipt['_report_payment_review'] == true)
          '_report_payment_review': true,
        if (receipt['_report_payment_issue'] != null)
          '_report_payment_issue': receipt['_report_payment_issue'],
        if (receipt['_report_payment_candidates'] != null)
          '_report_payment_candidates': receipt['_report_payment_candidates'],
        if (receipt['_report_payment_match_blocker'] != null)
          '_report_payment_match_blocker': receipt['_report_payment_match_blocker'],
      };
    }

    final result = <ReportRow>[];
    for (final row in rows) {
      if (supersededJournalRows.contains(row)) continue;
      final parts = matched[row['id'].toString()] ?? const <ReportRow>[];
      if (parts.isEmpty) {
        final confirmed = confirmedByLedger[row['id']?.toString()];
        result.add(confirmed == null
            ? row
            : {...row, '_report_confirmed_payment_match': confirmed});
        continue;
      }
      final gross = reportCents(row['amount']);
      final sum = parts.fold<int>(
        0,
        (n, r) => n + (reportCents(r['amount']) ?? 0),
      );
      if (parts.length == 1) {
        result.add({
          ...decorate(row, parts.single),
          if (sum != gross) '_report_tax_review': true,
        });
      } else if (gross != null && gross > 0 && sum == gross) {
        final retained = reportCents(
          row['reporting_status'] == 'verified'
              ? row['reporting_amount'] ?? row['amount']
              : row['amount'],
        );
        var allocatedGross = 0, allocatedRetained = 0;
        for (final part in parts) {
          final amount = reportCents(part['amount'])!;
          allocatedGross += amount;
          final cumulativeRetained = retained == null
              ? null
              : (allocatedGross * retained / gross).round();
          result.add(
            decorate({
              ...row,
              'id':
                  '${row['id']}:${part['receipt_id'] ?? part['operation_id'] ?? part['server_payment_id']}',
              'amount': amount / 100,
              if (cumulativeRetained != null)
                'reporting_amount':
                    (cumulativeRetained - allocatedRetained) / 100,
            }, part),
          );
          allocatedRetained = cumulativeRetained ?? 0;
        }
      } else {
        result.add({...row, '_report_tax_review': true});
      }
    }
    for (final r in supplemental) {
      final candidate = proposals[r];
      final confirmed = confirmedByLedger[candidate?.transactionId];
      if (candidate != null && confirmed == candidate) continue;
      result.add(
        decorate({
          'id':
              'report-receipt:${r['receipt_id'] ?? r['operation_id'] ?? r['server_payment_id']}',
          'direction': 'income',
          'amount': r['amount'],
          'transaction_date': r['transaction_date'],
          'received_at': r['received_at'],
          'reporting_status': 'unverified',
          if (r['_report_payment_review'] == true)
            '_report_payment_review': true,
          if (candidate != null && confirmed == null)
            '_report_payment_match_candidate': candidate,
        }, r),
      );
    }
    // Some legacy customer payments were saved separately from the invoice
    // journal. Only suggest a one-to-one match backed by a closed receipt.
    String? payerKey(Object? name) {
      final value = name?.toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
      return value == null || !value.contains(' ') ? null : value;
    }

    (String, DateTime, int)? exactKey(Object? name, ReportRow row) {
      final payer = payerKey(name);
      final day = reportDate(row['transaction_date']);
      final cents = reportCents(row['amount']);
      if (payer == null || day == null || cents == null || cents <= 0) return null;
      return (payer, day, cents);
    }

    final unlinked = <(String, DateTime, int), List<ReportRow>>{};
    final closed = <(String, DateTime, int), List<(ReportRow, String)>>{};
    for (final row in result) {
      if (row['direction'] != 'income' || reportVoided(row) ||
          row['_report_payment_review'] == true ||
          row['_report_confirmed_payment_match'] != null) {
        continue;
      }
      final invoiceId = document(row);
      if (invoiceId == null) {
        if (row['kind'] != 'customer_payment' || row['job_id'] != null ||
            paymentKeys(row).isNotEmpty) {
          continue;
        }
        final key = exactKey(row['counterparty'], row);
        if (key != null) (unlinked[key] ??= []).add(row);
      } else {
        final invoice = invoiceById[invoiceId];
        final closure = closedReceiptCents[invoiceId];
        if (invoice == null || !DocumentPresentation(invoice).isClosed ||
            reportVoided(invoice) || closure == null || closure.length != 1) {
          continue;
        }
        final key = exactKey(invoice['customer_name'], row);
        final proof = closure.entries.single;
        if (key != null && proof.value == key.$3) {
          (closed[key] ??= []).add((row, proof.key));
        }
      }
    }
    final suppressed = <ReportRow>{};
    for (final entry in unlinked.entries) {
      final linked = closed[entry.key];
      if (linked?.length != 1 || entry.value.length != 1) continue;
      final duplicate = entry.value.single;
      final transactionId = duplicate['id']?.toString();
      if (transactionId == null || financialById[transactionId]?.length != 1) continue;
      final (payment, receiptId) = linked!.single;
      final match = (
        invoiceId: document(payment)!,
        receiptId: receiptId,
        transactionId: transactionId,
        date: entry.key.$2.toIso8601String().substring(0, 10),
        receiptCents: entry.key.$3,
        ledgerCents: entry.key.$3,
      );
      if (confirmedMatches.contains(match)) {
        suppressed.add(duplicate);
        payment['_report_confirmed_payment_match'] = match;
        payment['_report_unlinked_duplicate'] = true;
      } else {
        duplicate['_report_payment_match_candidate'] = match;
        duplicate['_report_unlinked_duplicate'] = true;
      }
    }
    return result.where((row) => !suppressed.contains(row)).toList();
  }
}
