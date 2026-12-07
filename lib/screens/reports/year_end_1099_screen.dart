import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../../core/briskers_colors.dart';
import '../../services/year_end_1099_drafts.dart';
import '../../services/year_end_1099_pdf.dart';
import '../../services/year_end_report.dart';
import '../../services/year_end_report_pdf.dart';
import '../../widgets/briskers_dialog.dart';
import '../payroll/approved_tasks_ui.dart';

class YearEnd1099Screen extends StatefulWidget {
  const YearEnd1099Screen({
    super.key,
    required this.report,
    required this.selections,
    required this.assertAuthorized,
    required this.loadRecipientTin,
    required this.draftStore,
    required this.initialDrafts,
  });

  final YearEndReport report;
  final Map<String, bool> selections;
  final VoidCallback assertAuthorized;
  final Future<String?> Function(String employeeId) loadRecipientTin;
  final YearEnd1099Drafts draftStore;
  final NecDraftSnapshot initialDrafts;

  @override
  State<YearEnd1099Screen> createState() => _YearEnd1099ScreenState();
}

class _YearEnd1099ScreenState extends State<YearEnd1099Screen> {
  NecTaxParty? _payer;
  final _forms = <String, NecRecipientForm>{};
  final _printSelection = <String>{};
  bool _busy = false;
  static final _currency = NumberFormat.simpleCurrency(locale: 'en_US');

  Iterable<YearEndPay> get _people => widget.report
      .selectedPeople(widget.selections)
      .where((row) => row.worksheet)
      .map((row) => row.pay);

  @override
  void initState() {
    super.initState();
    _payer = widget.initialDrafts.payer;
    _forms.addAll(widget.initialDrafts.recipients);
    _printSelection.addAll(_forms.keys);
  }

  void _notify(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _editPayer() async {
    setState(() => _busy = true);
    try {
      widget.assertAuthorized();
      final fields = await showDialog<_TaxFields>(
        context: context,
        builder: (_) => _TaxDetailsDialog(party: _payer),
      );
      if (!mounted || fields == null) return;
      widget.assertAuthorized();
      await widget.draftStore.savePayer(fields.party);
      if (mounted) setState(() => _payer = fields.party);
    } catch (_) {
      _notify('Could not save payer details on this device. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editRecipient(YearEndPay person) async {
    final id = person.employee.id;
    final prior = _forms[id];
    setState(() => _busy = true);
    try {
      widget.assertAuthorized();
      final savedTin = prior == null ? await widget.loadRecipientTin(id) : null;
      if (!mounted) return;
      widget.assertAuthorized();
      final fields = await showDialog<_TaxFields>(
        context: context,
        builder: (_) => _TaxDetailsDialog(
          party: prior?.party,
          recipientName: person.name,
          savedTin: savedTin,
          existingForm: prior,
          recordedPaidCents: person.paidCents,
        ),
      );
      final form = fields?.recipient;
      if (!mounted || form == null) return;
      widget.assertAuthorized();
      await widget.draftStore.saveRecipient(id, form);
      if (!mounted) return;
      setState(() {
        _forms[id] = form;
        if (prior == null) _printSelection.add(id);
      });
    } catch (_) {
      _notify(
        'Could not open or save the recipient details. Try opening the report again.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _output({required bool accountant}) async {
    final payer = _payer;
    if (payer == null || _busy) return;
    final people = _people.toList();
    if (accountant &&
        people.any((person) => !_forms.containsKey(person.employee.id))) {
      return;
    }
    final forms = [
      for (final person in people)
        if (accountant || _printSelection.contains(person.employee.id))
          ?_forms[person.employee.id],
    ];
    if (forms.isEmpty) return;
    setState(() => _busy = true);
    try {
      widget.assertAuthorized();
      if (accountant) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => BriskersDialog(
            title: 'Share with accountant',
            content: const Text(
              'This PDF includes the expense report, worksheets, and the prepared '
              '1099 forms with full taxpayer IDs. Use your accountant’s secure delivery method.',
            ),
            actions: [
              OutlinedButton(
                style: BriskersDialog.cancelStyle,
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: _taxButtonStyle,
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Open share options'),
              ),
            ],
          ),
        );
        if (!mounted || confirmed != true) return;
        widget.assertAuthorized();
        final bytes = await YearEndReportPdf.build(
          widget.report,
          widget.selections,
          payer: payer,
          forms: forms,
        );
        if (!mounted) return;
        widget.assertAuthorized();
        await Printing.sharePdf(
          bytes: bytes,
          filename: 'Briskers-2026-Accountant-Package.pdf',
        );
      } else {
        final bytes = await YearEnd1099Pdf.printPacket(payer, forms);
        if (!mounted) return;
        widget.assertAuthorized();
        await Printing.layoutPdf(
          name: 'Briskers 2026 1099-NEC recipient copies',
          format: PdfPageFormat.letter,
          dynamicLayout: false,
          onLayout: (_) {
            if (!mounted) throw StateError('The print screen closed.');
            widget.assertAuthorized();
            return bytes;
          },
        );
      }
    } catch (_) {
      _notify(
        'Could not prepare the PDF. Check the selected forms and try again.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final people = _people.toList();
    final allReady =
        people.isNotEmpty &&
        people.every((person) => _forms.containsKey(person.employee.id));
    return Scaffold(
      appBar: const ApprovedTasksHeader(title: '2026 1099-NEC'),
      backgroundColor: taskCanvas,
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'Confirm each recipient’s W-9 and final reportable amount before printing. '
              'Drafts are saved securely on this device.',
            ),
          ),
          Card(
            child: ListTile(
              title: const Text('Payer information'),
              subtitle: Text(_payer?.name ?? 'Needed for every form'),
              trailing: TextButton(
                onPressed: _busy ? null : _editPayer,
                child: Text(_payer == null ? 'Enter payer' : 'Edit payer'),
              ),
            ),
          ),
          for (final person in people)
            Card(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    CheckboxListTile(
                      title: Text(person.name),
                      subtitle: Text(
                        _forms.containsKey(person.employee.id)
                            ? 'Ready to print'
                            : 'W-9 details and reportable amount needed',
                      ),
                      value: _printSelection.contains(person.employee.id),
                      onChanged:
                          _busy || !_forms.containsKey(person.employee.id)
                          ? null
                          : (selected) => setState(() {
                              if (selected == true) {
                                _printSelection.add(person.employee.id);
                              } else {
                                _printSelection.remove(person.employee.id);
                              }
                            }),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _editRecipient(person),
                      child: Text(
                        _forms.containsKey(person.employee.id)
                            ? 'Edit form'
                            : 'Prepare form',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: _taxButtonStyle,
            onPressed: _busy || _payer == null || _printSelection.isEmpty
                ? null
                : () => _output(accountant: false),
            icon: const Icon(Icons.print_outlined),
            label: Text('Print selected (${_printSelection.length})'),
          ),
          OutlinedButton.icon(
            onPressed: _busy || _payer == null || !allReady
                ? null
                : () => _output(accountant: true),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Share accountant package'),
          ),
        ],
      ),
    );
  }
}

final _taxButtonStyle = FilledButton.styleFrom(
  backgroundColor: BriskersColors.tabGray,
);

typedef _TaxFields = ({NecTaxParty party, NecRecipientForm? recipient});

class _TaxDetailsDialog extends StatefulWidget {
  const _TaxDetailsDialog({
    this.party,
    this.recipientName,
    this.savedTin,
    this.existingForm,
    this.recordedPaidCents,
  });

  final NecTaxParty? party;
  final String? recipientName, savedTin;
  final NecRecipientForm? existingForm;
  final int? recordedPaidCents;

  @override
  State<_TaxDetailsDialog> createState() => _TaxDetailsDialogState();
}

class _TaxDetailsDialogState extends State<_TaxDetailsDialog> {
  final _formKey = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _inputs;
  bool _confirmed = false, _showTin = false;
  bool get _payer => widget.recipientName == null;
  String _text(String key) => _inputs[key]!.text.trim();
  String _amount(int? cents) =>
      cents == null ? '' : (cents / 100).toStringAsFixed(2);

  @override
  void initState() {
    super.initState();
    final party = widget.party;
    final saved = widget.existingForm;
    _inputs = {
      for (final entry in {
        'Name on tax return': party?.name ?? widget.recipientName,
        'Taxpayer ID with hyphens': party?.tin ?? widget.savedTin,
        'Street address': party?.street,
        'Suite or apartment': party?.unit,
        'City': party?.city,
        'State': party?.state,
        'ZIP code': party?.postalCode,
        'Country': party?.country ?? 'US',
        'Contact phone': party?.phone,
        'Reportable compensation (box 1a)': _amount(saved?.compensationCents),
        'Federal tax withheld (box 4)': _amount(saved?.federalWithholdingCents),
        'State tax withheld (box 5)': _amount(saved?.stateWithholdingCents),
        'State and payer state number (box 6)': saved?.payerStateNumber,
        'State income (box 7)': _amount(saved?.stateIncomeCents),
        'Account number': saved?.accountNumber,
      }.entries)
        entry.key: TextEditingController(text: entry.value),
    };
    _confirmed = saved != null;
  }

  @override
  void dispose() {
    for (final input in _inputs.values) {
      input.dispose();
    }
    super.dispose();
  }

  Widget _field(
    String label, {
    bool required = true,
    bool money = false,
    bool tin = false,
    int maxLength = 90,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: _inputs[label],
      maxLength: maxLength,
      obscureText: tin && !_showTin,
      onChanged: (_) {
        if (!_payer && _confirmed) setState(() => _confirmed = false);
      },
      enableSuggestions: !tin,
      autocorrect: !tin,
      keyboardType: money
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        border: const OutlineInputBorder(),
        suffixIcon: tin
            ? IconButton(
                tooltip: _showTin ? 'Hide taxpayer ID' : 'Show taxpayer ID',
                onPressed: () => setState(() => _showTin = !_showTin),
                icon: Icon(_showTin ? Icons.visibility_off : Icons.visibility),
              )
            : null,
      ),
      validator: (_) {
        final value = _text(label);
        if (required && value.isEmpty) return 'Required';
        if (tin && !NecTaxParty.validTin(value)) {
          return 'Enter a formatted SSN or EIN';
        }
        if (money &&
            value.isNotEmpty &&
            NecRecipientForm.parseAmount(value) == null) {
          return 'Enter a dollar amount with up to two decimals';
        }
        return null;
      },
    ),
  );

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    final party = NecTaxParty(
      name: _text('Name on tax return'),
      tin: _text('Taxpayer ID with hyphens'),
      street: _text('Street address'),
      unit: _text('Suite or apartment'),
      city: _text('City'),
      state: _text('State'),
      postalCode: _text('ZIP code'),
      country: _text('Country'),
      phone: _text('Contact phone'),
    );
    final recipient = _payer
        ? null
        : NecRecipientForm(
            party: party,
            compensationCents: NecRecipientForm.parseAmount(
              _text('Reportable compensation (box 1a)'),
            )!,
            federalWithholdingCents: NecRecipientForm.parseAmount(
              _text('Federal tax withheld (box 4)'),
            ),
            stateWithholdingCents: NecRecipientForm.parseAmount(
              _text('State tax withheld (box 5)'),
            ),
            payerStateNumber: _text('State and payer state number (box 6)'),
            stateIncomeCents: NecRecipientForm.parseAmount(
              _text('State income (box 7)'),
            ),
            accountNumber: _text('Account number'),
          );
    if (recipient != null && !recipient.complete) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Enter the state and payer state number for the state amounts.',
          ),
        ),
      );
      return;
    }
    Navigator.pop(context, (party: party, recipient: recipient));
  }

  @override
  Widget build(BuildContext context) => BriskersDialog(
    title: _payer ? 'Payer information' : '1099-NEC · ${widget.recipientName}',
    content: Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_payer && widget.recordedPaidCents != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Recorded payments: ${_YearEnd1099ScreenState._currency.format(widget.recordedPaidCents! / 100)}. '
                'Enter the amount to report on the form below.',
              ),
            ),
          _field('Name on tax return'),
          _field('Taxpayer ID with hyphens', tin: true, maxLength: 11),
          _field('Street address'),
          _field('Suite or apartment', required: false, maxLength: 16),
          _field('City', maxLength: 45),
          _field('State', maxLength: 25),
          _field('ZIP code', maxLength: 16),
          _field('Country', maxLength: 12),
          if (_payer) _field('Contact phone', maxLength: 24),
          if (!_payer) ...[
            _field(
              'Reportable compensation (box 1a)',
              money: true,
              maxLength: 19,
            ),
            _field(
              'Federal tax withheld (box 4)',
              required: false,
              money: true,
              maxLength: 19,
            ),
            _field(
              'State tax withheld (box 5)',
              required: false,
              money: true,
              maxLength: 19,
            ),
            _field(
              'State and payer state number (box 6)',
              required: false,
              maxLength: 30,
            ),
            _field(
              'State income (box 7)',
              required: false,
              money: true,
              maxLength: 19,
            ),
            _field('Account number', required: false, maxLength: 25),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'I reviewed the W-9 details and final reportable amounts.',
              ),
              value: _confirmed,
              onChanged: (value) => setState(() => _confirmed = value ?? false),
            ),
          ],
        ],
      ),
    ),
    actions: [
      OutlinedButton(
        style: BriskersDialog.cancelStyle,
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        style: _taxButtonStyle,
        onPressed: _payer || _confirmed ? _save : null,
        child: const Text('Save'),
      ),
    ],
  );
}
