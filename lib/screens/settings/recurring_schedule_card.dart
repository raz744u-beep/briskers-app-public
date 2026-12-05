import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_colors.dart';
import '../../services/offline_recurring_repository.dart';
import '../../widgets/briskers_dialog.dart';

final _currency = NumberFormat.simpleCurrency(locale: 'en_US');
final _date = DateFormat('MMM d, yyyy', 'en_US');

String _dateLabel(Object? raw) {
  final value = DateTime.tryParse(raw?.toString() ?? '');
  return value == null ? 'Date unavailable' : _date.format(value);
}

bool _income(RecurringRow row) => row['direction'] == 'income';
Color _amountColor(RecurringRow row) =>
    _income(row) ? BriskersColors.tabGreen : const Color(0xFFC62828);
String _amount(RecurringRow row) => _currency.format(
  (row['amount_minor'] as int) / (_income(row) ? 100 : -100),
);
String _name(RecurringRow row) =>
    (row['counterparty'] ?? row['category'] ?? 'Recurring transaction')
        .toString();
String? _syncLabel(RecurringRow row) => switch (row['_state']) {
  'pending' => 'Pending sync',
  'conflict' => 'Needs review',
  _ => null,
};

String _cadence(RecurringRow rule) {
  final interval = rule['interval_count'] as int;
  final frequency = rule['frequency'];
  if (interval == 1) {
    return switch (frequency) {
      'daily' => 'Daily',
      'weekly' => 'Weekly',
      'monthly' => 'Monthly',
      _ => 'Yearly',
    };
  }
  final unit = switch (frequency) {
    'daily' => 'days',
    'weekly' => 'weeks',
    'monthly' => 'months',
    _ => 'years',
  };
  return 'Every $interval $unit';
}

class RecurringScheduleCard extends StatelessWidget {
  const RecurringScheduleCard({
    super.key,
    required this.rule,
    required this.history,
    this.onOpen,
    this.onStop,
    this.onOpenEntry,
    this.onAttach,
    this.onCorrect,
  });

  final RecurringRow rule;
  final List<RecurringRow> history;
  final VoidCallback? onOpen;
  final VoidCallback? onStop;
  final ValueChanged<RecurringRow>? onOpenEntry, onAttach, onCorrect;

  Future<void> _confirmStop(BuildContext context) async {
    final stop = onStop;
    if (stop == null) return;
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => BriskersDialog(
        title: 'Stop repeating?',
        icon: Icons.event_repeat_outlined,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _name(rule),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text('${_cadence(rule)} · ${_amount(rule)}'),
            const SizedBox(height: 14),
            const Text(
              'Future entries for this schedule will stop. Previously recorded transactions stay in your history.',
            ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: BriskersDialog.confirmStyle(destructive: true),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Stop repeating'),
          ),
        ],
      ),
    );
    if (context.mounted && answer == true) stop();
  }

  @override
  Widget build(BuildContext context) {
    final repeating = rule['is_repeating'] == true;
    final showStop = repeating && rule['_state'] != 'conflict';
    final color = _amountColor(rule);
    final sync = _syncLabel(rule);
    final paused = rule['paused_reason'];
    final label = repeating
        ? '${_cadence(rule)} · Next ${_dateLabel(rule['next_date'])}'
        : '${_cadence(rule)} · Stopped';
    return Card(
      margin: EdgeInsets.zero,
      color: Theme.of(context).colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            right: null,
            child: SizedBox(
              width: 4,
              child: ColoredBox(
                color: _income(rule) ? color : BriskersColors.expenses,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: onOpen,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            12,
                            12,
                            showStop ? 0 : 12,
                            10,
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor: color.withValues(alpha: 0.10),
                                child: Icon(
                                  repeating
                                      ? Icons.event_repeat_outlined
                                      : Icons.event_busy_outlined,
                                  color: color,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _name(rule),
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      label,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                    if (paused != null || sync != null)
                                      Text(
                                        [
                                          if (paused != null) '$paused',
                                          ?sync,
                                        ].join(' · '),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.labelSmall,
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 120,
                                ),
                                child: Text(
                                  _amount(rule),
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: color,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (showStop)
                      IconButton(
                        tooltip: 'Stop repeating ${_name(rule)}',
                        color: BriskersColors.destructive,
                        icon: const Icon(Icons.stop_circle_outlined),
                        onPressed: onStop == null
                            ? null
                            : () => _confirmStop(context),
                      ),
                  ],
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                RecurringScheduleHistory(
                  entries: history,
                  kind: _income(rule) ? 'transactions' : 'expenses',
                  onOpen: onOpenEntry,
                  onAttach: onAttach,
                  onCorrect: onCorrect,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class RecurringScheduleHistory extends StatefulWidget {
  const RecurringScheduleHistory({
    super.key,
    required this.entries,
    this.kind = 'transactions',
    this.heading = 'History',
    this.showPayee = false,
    this.onOpen,
    this.onAttach,
    this.onCorrect,
  });

  final List<RecurringRow> entries;
  final String kind, heading;
  final bool showPayee;
  final ValueChanged<RecurringRow>? onOpen, onAttach, onCorrect;

  @override
  State<RecurringScheduleHistory> createState() =>
      _RecurringScheduleHistoryState();
}

class _RecurringScheduleHistoryState extends State<RecurringScheduleHistory> {
  static const _pageSize = 5;
  int _visible = 0;

  @override
  Widget build(BuildContext context) {
    final count = widget.entries.length;
    final expanded = _visible > 0 && count > 0;
    final countLabel = count == 0
        ? 'No ${widget.kind} yet'
        : '$count ${count == 1 ? (widget.kind == 'expenses' ? 'expense' : 'transaction') : widget.kind}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: true,
          minTileHeight: 46,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: const Icon(Icons.history, size: 19),
          title: Text(
            '${widget.heading} · $countLabel',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          trailing: count == 0
              ? null
              : Icon(expanded ? Icons.expand_less : Icons.expand_more),
          onTap: count == 0
              ? null
              : () => setState(() => _visible = expanded ? 0 : _pageSize),
        ),
        if (expanded) ...[
          for (final (index, entry) in widget.entries.take(_visible).indexed)
            _entry(context, entry, index),
          if (_visible < count)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: TextButton(
                  onPressed: () => setState(() => _visible += _pageSize),
                  child: const Text('Show more'),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _entry(BuildContext context, RecurringRow row, int index) {
    final label = _dateLabel(row['date']);
    final sync = _syncLabel(row);
    final amountStyle = TextStyle(
      color: _amountColor(row),
      fontWeight: FontWeight.w800,
    );
    return ColoredBox(
      color: index.isEven
          ? Theme.of(context).colorScheme.surfaceContainerLow
          : Theme.of(context).colorScheme.surface,
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: widget.onOpen == null ? null : () => widget.onOpen!(row),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 0, 9),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.showPayee ? _name(row) : label,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          if (widget.showPayee || sync != null)
                            Text(
                              [if (widget.showPayee) label, ?sync].join(' · '),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(
                        _amount(row),
                        textAlign: TextAlign.end,
                        style: amountStyle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Attach receipt',
            icon: const Icon(Icons.add_a_photo_outlined, size: 18),
            onPressed: widget.onAttach == null
                ? null
                : () => widget.onAttach!(row),
          ),
          IconButton(
            tooltip: 'Correct amount',
            icon: const Icon(Icons.edit_outlined, size: 18),
            onPressed: widget.onCorrect == null || row['_state'] == 'conflict'
                ? null
                : () => widget.onCorrect!(row),
          ),
        ],
      ),
    );
  }
}
