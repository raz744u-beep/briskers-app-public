import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../services/briskers_api.dart';
import '../../services/offline_recurring_repository.dart';

/// Edit recurrence of an existing, general expense without modifying the
/// posted transaction or its receipt. Stopping affects only future entries.
class TransactionRecurringDialog extends StatefulWidget {
  const TransactionRecurringDialog({
    super.key,
    required this.businessId,
    required this.transactionId,
    required this.transaction,
    this.saveLocally,
    this.api = const BriskersApi(),
  });

  final String businessId;
  final String transactionId;
  final Map<String, dynamic> transaction;
  final Future<void> Function(Map<String, dynamic> changes)? saveLocally;
  final BriskersApi api;

  @override
  State<TransactionRecurringDialog> createState() =>
      _TransactionRecurringDialogState();
}

class _TransactionRecurringDialogState
    extends State<TransactionRecurringDialog> {
  String _frequency = 'monthly';
  late final DateTime? _sourceDate;
  DateTime? _nextDate;
  DateTime? _endDate;
  bool _saving = false;
  String? _error;

  Map<String, dynamic>? get _rule {
    final raw = widget.transaction['recurring_rule'];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  bool get _active => _rule?['is_repeating'] == true;

  @override
  void initState() {
    super.initState();
    final sourceDate = widget.transaction['date'] ??
        widget.transaction['transaction_date'];
    _sourceDate = DateTime.tryParse(sourceDate?.toString() ?? '');
    final rule = _rule;
    final frequency = rule?['frequency']?.toString() ?? 'monthly';
    final interval =
        int.tryParse(rule?['interval_count']?.toString() ?? '') ?? 1;
    _frequency = frequency == 'weekly' && interval == 2
        ? 'biweekly'
        : frequency;
    _nextDate =
        DateTime.tryParse(rule?['next_date']?.toString() ?? '') ??
        _nextFromSource();
    _endDate = DateTime.tryParse(rule?['end_date']?.toString() ?? '');
  }

  (String, int) get _repeatParts {
    final rule = _rule;
    final (frequency, interval) = _frequency == 'biweekly'
        ? ('weekly', 2)
        : (_frequency, 1);
    final savedInterval = int.tryParse(rule?['interval_count']?.toString() ?? '');
    return (
      frequency,
      _frequency != 'biweekly' &&
          frequency == rule?['frequency'] &&
          savedInterval != null &&
          savedInterval > 0
          ? savedInterval
          : interval,
    );
  }

  DateTime? _nextFromSource() {
    final sourceDate = _sourceDate;
    if (sourceDate == null) return null;
    final (frequency, interval) = _repeatParts;
    return DateTime.parse(OfflineRecurringRepository.nextDate(
      OfflineRecurringRepository.dateText(sourceDate),
      frequency,
      interval,
      onOrAfter: OfflineRecurringRepository.dateText(DateTime.now()),
    ));
  }

  String _displayDate(DateTime date) =>
      '${date.month}/${date.day}/${date.year}';

  Future<void> _saveLocal({required bool repeating}) {
    final (frequency, interval) = _repeatParts;
    return widget.saveLocally!({
      'frequency': frequency,
      'interval_count': interval,
      'next_date': _nextDate?.toIso8601String().substring(0, 10),
      'end_date': _endDate?.toIso8601String().substring(0, 10),
      'is_repeating': repeating,
    });
  }

  Future<void> _pickNext() async {
    final initialDate = _nextDate ?? DateTime.now();
    final earliest = DateTime(2000);
    final latest = DateTime.now().add(const Duration(days: 3650));
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: initialDate.isBefore(earliest) ? initialDate : earliest,
      lastDate: initialDate.isAfter(latest) ? initialDate : latest,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _nextDate = picked;
      if (_endDate != null && _endDate!.isBefore(picked)) {
        _endDate = null;
      }
    });
  }

  Future<void> _pickEnd() async {
    final nextDate = _nextDate;
    if (nextDate == null) return;
    final initialDate = _endDate ?? nextDate.add(const Duration(days: 365));
    final latest = DateTime.now().add(const Duration(days: 7300));
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate.isBefore(nextDate) ? nextDate : initialDate,
      firstDate: nextDate,
      lastDate: initialDate.isAfter(latest) ? initialDate : latest,
    );
    if (picked != null && mounted) setState(() => _endDate = picked);
  }

  Future<void> _save() async {
    if (_saving) return;
    final nextDate = _nextDate;
    if (nextDate == null) {
      setState(() => _error = 'Choose the next occurrence date.');
      return;
    }
    final accountId = widget.transaction['account_id']?.toString() ?? '';
    final categoryId = widget.transaction['category_id']?.toString() ?? '';
    final amount = num.tryParse(widget.transaction['amount']?.toString() ?? '');
    if (widget.saveLocally == null &&
        (accountId.isEmpty ||
            categoryId.isEmpty ||
            amount == null ||
            !amount.isFinite ||
            amount <= 0)) {
      setState(() {
        _error =
            'A valid amount, account and category are required '
            'to schedule this transaction.';
      });
      return;
    }
    if (_endDate != null && _endDate!.isBefore(nextDate)) {
      setState(() => _error = 'End date cannot precede the next date.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.saveLocally != null) {
        await _saveLocal(repeating: true);
      } else {
        final parts = _repeatParts;
        await widget.api.saveRecurringTransaction(
          widget.businessId,
          ruleId: _rule?['id']?.toString(),
          sourceTransactionId: widget.transactionId,
          direction: widget.transaction['direction']?.toString() == 'income'
              ? 'income'
              : 'expense',
          vendorId: widget.transaction['counterparty_id']?.toString(),
          accountId: accountId,
          categoryId: categoryId,
          amount: amount!,
          remarks: widget.transaction['remarks']?.toString(),
          frequency: parts.$1,
          intervalCount: parts.$2,
          nextDate: nextDate,
          endDate: _endDate,
        );
      }
      if (mounted && ModalRoute.isCurrentOf(context) != false) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _stop() async {
    final ruleId = _rule?['id']?.toString() ?? '';
    if (_saving || ruleId.isEmpty) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (widget.saveLocally != null) {
        await _saveLocal(repeating: false);
      } else {
        await widget.api.stopRecurringTransaction(widget.businessId, ruleId);
      }
      if (mounted && ModalRoute.isCurrentOf(context) != false) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final nextDate = _nextDate;
    final dialog = AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      title: Text(_active
          ? 'Manage recurring transaction'
          : _rule == null
              ? 'Make recurring'
              : 'Resume recurring transaction'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Use this expense’s payee, account, category and amount '
              'for future occurrences. The original expense and receipt '
              'remain unchanged.',
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _frequency,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Repeat',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'daily', child: Text('Daily')),
                DropdownMenuItem(value: 'weekly', child: Text('Weekly')),
                DropdownMenuItem(
                  value: 'biweekly',
                  child: Text('Every 2 weeks', overflow: TextOverflow.ellipsis),
                ),
                DropdownMenuItem(value: 'monthly', child: Text('Monthly')),
                DropdownMenuItem(value: 'yearly', child: Text('Yearly')),
              ],
              onChanged: _saving ? null : (value) {
                if (value == null || value == _frequency) return;
                setState(() {
                  _frequency = value;
                  if (_rule == null) _nextDate = _nextFromSource();
                });
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_repeat_outlined),
              title: const Text('Next occurrence'),
              subtitle: Text(
                nextDate == null ? 'Choose date' : _displayDate(nextDate),
              ),
              onTap: _saving ? null : _pickNext,
              trailing: const Icon(Icons.chevron_right),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_busy_outlined),
              title: const Text('End date'),
              subtitle: Text(_endDate == null
                  ? 'No end date' : _displayDate(_endDate!)),
              onTap: _saving || nextDate == null ? null : _pickEnd,
              trailing: _endDate == null
                  ? const Icon(Icons.chevron_right)
                  : IconButton(
                      tooltip: 'Remove end date',
                      onPressed: _saving ? null
                          : () => setState(() => _endDate = null),
                      icon: const Icon(Icons.close),
                    ),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (_active)
          TextButton(
            onPressed: _saving ? null : _stop,
            child: const Text('Stop repeating'),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: BriskersColors.expenses,
          ),
          onPressed: _saving ? null : _save,
          child: Text(_saving
              ? 'Saving...'
              : _active ? 'Save schedule' : 'Start repeating'),
        ),
      ],
    );
    return PopScope(canPop: !_saving, child: dialog);
  }
}
