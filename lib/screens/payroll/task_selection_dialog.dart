import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../core/job_display_description.dart';
import '../../core/job_status_style.dart';

const _teal = Color(0xFF00897E);

/// Shared presentation for the existing service and mechanic selection flow.
/// Selection only returns the original object; it does not create billed work.
Future<T?> showTaskSelection<T>(
  BuildContext context, {
  required String title,
  required List<T> options,
  required String Function(T) label,
  required String Function(T) description,
}) {
  T? selected;
  return showDialog<T>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        backgroundColor: Colors.white,
        title: Text(
          title,
          style: const TextStyle(color: _teal, fontWeight: FontWeight.w700),
        ),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        content: SizedBox(
          width: 420,
          height: 320,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: options.length,
            separatorBuilder: (_, index) => const SizedBox(height: 6),
            itemBuilder: (_, index) {
              final option = options[index];
              final chosen = identical(selected, option);
              final name = label(option).trim();
              final detail = description(option).trim();
              return Material(
                color: chosen
                    ? const Color(0xFFE0F2EF)
                    : const Color(0xFFF7F9FA),
                borderRadius: BorderRadius.circular(10),
                child: ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(
                      color: chosen ? _teal : const Color(0xFFE0E5E7),
                    ),
                  ),
                  title: Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: detail.isEmpty || detail == name
                      ? null
                      : Text(
                          detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF64748B),
                            fontSize: 13,
                          ),
                        ),
                  trailing: Icon(
                    chosen ? Icons.check_circle : Icons.radio_button_unchecked,
                    color: chosen ? _teal : const Color(0xFF94A3B8),
                  ),
                  selectedColor: _teal,
                  selected: chosen,
                  onTap: () => update(() => selected = option),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            style: TextButton.styleFrom(foregroundColor: _teal),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: selected == null
                ? null
                : () => Navigator.pop(dialog, selected),
            style: FilledButton.styleFrom(
              backgroundColor: _teal,
              foregroundColor: Colors.white,
            ),
            child: const Text('Continue'),
          ),
        ],
      ),
    ),
  );
}

Future<String?> showTaskHours(BuildContext context, {int? initialMinutes}) async {
  final input = TextEditingController(
    text: initialMinutes == null ? null : (initialMinutes / 60).toStringAsFixed(2),
  );
  try {
    return await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          final hours = double.tryParse(input.text.trim());
          return AlertDialog(
            backgroundColor: Colors.white,
            title: const Text(
              'Assign labor',
              style: TextStyle(color: _teal, fontWeight: FontWeight.w700),
            ),
            content: TextField(
              controller: input,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (_) => update(() {}),
              decoration: const InputDecoration(
                labelText: 'Mechanic hours',
                border: OutlineInputBorder(),
                focusedBorder: OutlineInputBorder(
                  borderSide: BorderSide(color: _teal, width: 2),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                style: TextButton.styleFrom(foregroundColor: _teal),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed:
                    hours == null ||
                        !hours.isFinite ||
                        hours < 0 ||
                        hours > 10000
                    ? null
                    : () => Navigator.pop(dialog, input.text.trim()),
                style: FilledButton.styleFrom(
                  backgroundColor: _teal,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Continue'),
              ),
            ],
          );
        },
      ),
    );
  } finally {
    Future<void>.delayed(const Duration(milliseconds: 400), input.dispose);
  }
}

Future<String?> showJobTaskSelection(
  BuildContext context,
  List<Map<String, dynamic>> jobs, {
  bool allowNew = true,
}) {
  var query = '';
  return showDialog<String>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) {
        final rows = jobs.where((job) {
          const fields = [
            'job_number',
            'invoice_number',
            'customer_name',
            'vehicle_label',
            'requested_work',
            'title',
          ];
          return fields
              .map((field) => job[field] ?? '')
              .join(' ')
              .toLowerCase()
              .contains(query);
        }).toList();
        return AlertDialog(
          backgroundColor: BriskersColors.surface,
          title: const Text(
            'Choose Job',
            style: TextStyle(
              color: BriskersColors.jobs,
              fontWeight: FontWeight.w700,
            ),
          ),
          contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          content: SizedBox(
            width: 420,
            height:
                (MediaQuery.sizeOf(context).height -
                        MediaQuery.viewInsetsOf(context).bottom -
                        260)
                    .clamp(80.0, 410.0),
            child: Column(
              children: [
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Job, invoice, customer, or vehicle',
                    prefixIcon: Icon(Icons.search, color: BriskersColors.jobs),
                  ),
                  onChanged: (value) =>
                      update(() => query = value.trim().toLowerCase()),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: rows.isEmpty
                      ? const Center(child: Text('No matching jobs'))
                      : ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final job = rows[index];
                            return _JobSelectionRow(
                              job: job,
                              onTap: () =>
                                  Navigator.pop(dialog, job['id'] as String),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              style: TextButton.styleFrom(foregroundColor: BriskersColors.jobs),
              child: const Text('Cancel'),
            ),
            if (allowNew)
              FilledButton(
                onPressed: () => Navigator.pop(dialog, 'new'),
                style: FilledButton.styleFrom(
                  backgroundColor: BriskersColors.jobs,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Create New Job'),
              ),
          ],
        );
      },
    ),
  );
}

class _JobSelectionRow extends StatelessWidget {
  const _JobSelectionRow({required this.job, required this.onTap});

  final Map<String, dynamic> job;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final number = job['job_number']?.toString().trim() ?? 'Job';
    final customer = job['customer_name']?.toString().trim() ?? '';
    final vehicle = job['vehicle_label']?.toString().trim() ?? '';
    final invoice = job['invoice_number']?.toString().trim() ?? '';
    final description = jobDisplayDescription(job);
    final status = job['status']?.toString().trim() ?? '';
    final statusLabel = switch (status.toLowerCase()) {
      'open' => 'Open',
      'in_progress' || 'in progress' => 'In Progress',
      'complete' || 'completed' => 'Completed',
      'closed' => 'Closed',
      _ => job['status_name']?.toString().trim() ?? status,
    };
    final statusColor = operationalJobStatusColor(
      status,
      job['status_color']?.toString(),
    );
    final detail = [
      if (invoice.isNotEmpty && invoice != '—') 'Invoice #$invoice',
      if (description.isNotEmpty) description,
    ].join(' · ');

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              customer.isEmpty ? number : '$number · $customer',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          if (statusLabel.isNotEmpty) ...[
            const SizedBox(width: 6),
            Flexible(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  child: Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Color.alphaBlend(Colors.black26, statusColor),
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: vehicle.isEmpty && detail.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (vehicle.isNotEmpty)
                  Text(vehicle, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (detail.isNotEmpty)
                  Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
      trailing: const Icon(Icons.chevron_right, color: BriskersColors.jobs),
      onTap: onTap,
    );
  }
}
