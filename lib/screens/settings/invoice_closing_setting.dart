import 'package:flutter/material.dart';

import '../../services/invoice_closing_preferences.dart';

class InvoiceClosingSetting extends StatefulWidget {
  const InvoiceClosingSetting({super.key, required this.businessId});

  final String businessId;

  @override
  State<InvoiceClosingSetting> createState() => _InvoiceClosingSettingState();
}

class _InvoiceClosingSettingState extends State<InvoiceClosingSetting> {
  late final _preferences = InvoiceClosingPreferences(widget.businessId);
  late final _loading = _preferences.load();
  bool? _saved;
  bool _saving = false;

  Future<void> _save(bool separateFinalization) async {
    setState(() => _saving = true);
    try {
      await _preferences.save(separateFinalization);
      if (mounted) setState(() => _saved = separateFinalization);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the invoice setting.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _loading,
    builder: (context, snapshot) {
      final separateFinalization = _saved ?? snapshot.data;
      return SwitchListTile(
        title: const Text('Finalize payments separately'),
        subtitle: Text(
          separateFinalization == true
              ? 'Show Finalize Received Payment on paid-in-full invoices.'
              : 'Close Invoice posts payments to Income and closes the invoice.',
        ),
        value: separateFinalization ?? false,
        onChanged: separateFinalization == null || _saving ? null : _save,
      );
    },
  );
}
