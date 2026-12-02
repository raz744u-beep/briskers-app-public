import 'package:flutter/material.dart';

import '../../local/local_database_provider.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/local_customer_delete.dart';

Future<bool?> showLocalCustomerDelete(
  BuildContext context, {
  required String businessId,
  required String customerId,
  required String customerName,
}) async {
  final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(businessId);
  final service = LocalCustomerDelete(localDatabase, grant);
  final preview = await service.preview(businessId, customerId);
  if (!context.mounted) return null;
  final selection = await showDialog<Set<LocalCustomerDeleteGroup>>(
    context: context,
    builder: (_) => _CustomerDeleteDialog(customerName, preview),
  );
  if (selection == null || !context.mounted) return null;
  await service.confirm(businessId, preview, selection);
  return selection.contains(LocalCustomerDeleteGroup.profile);
}

class _CustomerDeleteDialog extends StatefulWidget {
  const _CustomerDeleteDialog(this.customerName, this.preview);

  final String customerName;
  final LocalCustomerDeletePreview preview;

  @override
  State<_CustomerDeleteDialog> createState() => _CustomerDeleteDialogState();
}

class _CustomerDeleteDialogState extends State<_CustomerDeleteDialog> {
  final _selected = <LocalCustomerDeleteGroup>{};

  @override
  Widget build(BuildContext context) {
    final counts = widget.preview.counts;
    final allSelected = _selected.containsAll(counts.keys);
    final error = _selected.isEmpty ? null : widget.preview.selectionError(_selected);
    return AlertDialog(
      title: const Text('Delete customer records?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.customerName, style: Theme.of(context).textTheme.titleMedium),
            const Text('Selected records and their unsent sync entries will be permanently removed.'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Select all'),
              value: allSelected,
              onChanged: (value) => setState(() {
                _selected.clear();
                if (value == true) _selected.addAll(counts.keys);
              }),
            ),
            for (final entry in counts.entries)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(entry.key.label),
                secondary: Text('${entry.value}'),
                value: _selected.contains(entry.key),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _selected.add(entry.key);
                  } else {
                    _selected.remove(entry.key);
                  }
                }),
              ),
            if (error != null)
              Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _selected.isEmpty || error != null
              ? null : () => Navigator.pop(context, Set.of(_selected)),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          child: const Text('Delete selected'),
        ),
      ],
    );
  }
}
