import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/connection_mode.dart';
import '../../core/briskers_colors.dart';
import '../../services/local_tax_settings_cache.dart';
import '../../services/briskers_api.dart';

class TaxInvoicingSettingsScreen extends StatefulWidget {
  const TaxInvoicingSettingsScreen({super.key, required this.businessId});

  final String businessId;

  @override
  State<TaxInvoicingSettingsScreen> createState() =>
      _TaxInvoicingSettingsScreenState();
}

class _TaxInvoicingSettingsScreenState
    extends State<TaxInvoicingSettingsScreen> {
  static const _api = BriskersApi();
  final _cache = LocalTaxSettingsCache();
  bool _canEdit = false;

  final _taxPercent = TextEditingController();
  final _warrantyMessage = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _taxPercent.dispose();
    _warrantyMessage.dispose();
    super.dispose();
  }

  String _percentText(Object? raw) {
    final rate = num.tryParse(raw?.toString() ?? '') ?? 0;
    var text = (rate * 100).toStringAsFixed(3);
    while (text.contains('.') && text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    return text;
  }

  Future<void> _load() async {
    var data = await _cache.load(widget.businessId);
    var canEdit = false;
    if (!BriskersConnectionModeController.instance.forceOffline) {
      try {
        data = await _cache.refresh(widget.businessId);
        canEdit = true;
      } catch (_) {
        // Keep the saved rate and warranty message if refresh fails.
      }
    }
    if (!mounted) return;
    setState(() {
      final rate = data?['sales_tax_rate'];
      _taxPercent.text = rate == null ? '' : _percentText(rate);
      _warrantyMessage.text =
          data?['invoice_warranty_message']?.toString() ?? '';
      _loading = false;
      _canEdit = canEdit;
      _error = canEdit
          ? null
          : data == null
          ? 'No invoicing settings are saved on this device. Connect to load them.'
          : 'Showing saved invoicing settings. Connect to make changes.';
    });
  }

  Future<void> _save() async {
    if (!_canEdit || BriskersConnectionModeController.instance.forceOffline) {
      return;
    }
    final percent = num.tryParse(_taxPercent.text.trim());
    if (percent == null || percent < 0 || percent > 100) {
      setState(() => _error = 'Enter a tax rate from 0 to 100%.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final updated = await _api.updateTaxSettings(
        widget.businessId,
        salesTaxRate: percent / 100,
        invoiceWarrantyMessage: _warrantyMessage.text.trim().isEmpty
            ? null
            : _warrantyMessage.text.trim(),
      );
      await _cache.save(widget.businessId, updated);
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Invoicing settings saved.')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Taxes & Invoicing')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Shop sales tax rate',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                const Text(
                  'This default rate is applied automatically to catalog items marked Taxable. Non-taxable items stay at 0%.',
                ),
                const SizedBox(height: 16),
                TextField(
                  readOnly: !_canEdit || _saving,
                  controller: _taxPercent,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Sales tax rate',
                    suffixText: '%',
                    border: OutlineInputBorder(),
                    helperText: 'Example: 9.45',
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'Invoice warranty message',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Optional. This text appears in the full-width Warranty Information section on customer invoices and estimates.',
                ),
                const SizedBox(height: 12),
                TextField(
                  inputFormatters: const [FirstLetterCapitalizationFormatter()],
                  readOnly: !_canEdit || _saving,
                  controller: _warrantyMessage,
                  minLines: 4,
                  maxLines: 8,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Warranty message',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: BriskersColors.invoices,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: !_canEdit || _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: const Text('Save invoicing settings'),
                ),
              ],
            ),
    );
  }
}
