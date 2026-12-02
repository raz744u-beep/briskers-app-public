import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/briskers_colors.dart';
import '../../core/vehicle_options.dart';
import '../../services/briskers_api.dart';
import '../../services/offline_customer_vehicle_admin_service.dart';
import '../../services/customer_workflow_preferences.dart';
import '../../widgets/briskers_dialog.dart';
import '../jobs/blank_invoice_setup_screen.dart';
import '../jobs/job_create_screen.dart';
import '../jobs/job_document_screen.dart';
import 'new_vehicle_screen.dart';

enum _NextCustomerAction { job, invoice, estimate }

class NewCustomerScreen extends StatefulWidget {
  const NewCustomerScreen({
    super.key,
    required this.businessId,
    this.roleCode = 'office',
    this.initialName = '',
    this.initialPhone = '',
    this.initialEmail = '',
    this.initialVehicle,
    this.returnCustomerId = false,
  });

  final String businessId;
  final String roleCode;
  final String initialName;
  final String initialPhone;
  final String initialEmail;
  final Map<String, dynamic>? initialVehicle;
  final bool returnCustomerId;

  @override
  State<NewCustomerScreen> createState() => _NewCustomerScreenState();
}

class _NewCustomerScreenState extends State<NewCustomerScreen> {
  static const _api = BriskersApi();
  final _offline = OfflineCustomerVehicleAdminService();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _address1 = TextEditingController();
  final _address2 = TextEditingController();
  final _city = TextEditingController();
  final _zip = TextEditingController();
  String? _state;

  String? _error;
  bool _busy = false;
  bool _createOnlineAccount = false;

  @override
  void initState() {
    super.initState();
    _name.text = widget.initialName;
    final digits = digitsOnly(widget.initialPhone);
    _phone.text = digits.length == 11 && digits.startsWith('1')
        ? formatUsPhone(digits.substring(1))
        : widget.initialPhone;
    _email.text = widget.initialEmail;
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _email.dispose();
    _address1.dispose();
    _address2.dispose();
    _city.dispose();
    _zip.dispose();
    super.dispose();
  }

  Future<void> _showCredentials(Map<String, dynamic> result) async {
    final email = result['email']?.toString() ?? _email.text.trim();
    final password = result['temporary_password']?.toString() ?? '';

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Online account created'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Give the customer these temporary login credentials:',
            ),
            const SizedBox(height: 12),
            SelectableText('Email: $email'),
            const SizedBox(height: 8),
            SelectableText('Temporary password: $password'),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(
                ClipboardData(text: 'Email: $email\nPassword: $password'),
              );
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Credentials copied.')),
              );
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final email = _email.text.trim();

    if (name.isEmpty) {
      setState(() => _error = 'Customer name is required.');
      return;
    }

    final phoneDigits = digitsOnly(_phone.text);
    if (phoneDigits.isNotEmpty && phoneDigits.length != 10) {
      setState(() => _error = 'Phone number must contain 10 digits.');
      return;
    }

    if (_createOnlineAccount && email.isEmpty) {
      setState(
        () => _error = 'An email address is required for an online account.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final billing = <String,dynamic>{
        if (_address1.text.trim().isNotEmpty) 'line1':_address1.text.trim(),
        if (_address2.text.trim().isNotEmpty) 'line2':_address2.text.trim(),
        if (_city.text.trim().isNotEmpty) 'city':_city.text.trim(),
        if ((_state ?? '').isNotEmpty) 'state':_state,
        if (_zip.text.trim().isNotEmpty) 'postal_code':_zip.text.trim(),
        'country':'US',
      };
      final phone = phoneDigits.isEmpty ? null : phoneDigits;
      final customerId = _createOnlineAccount
          ? await _api.createCustomer(widget.businessId,
              name:name,phone:phone,
              email:email.isEmpty ? null : email,
              billingAddress:billing)
          : await _offline.queueCustomerCreate(widget.businessId,
              name:name,phone:phone,
              email:email.isEmpty ? null : email,
              billingAddress:billing);

      if (_createOnlineAccount) {
        final credentials = await _api.customerAccountAction(
          widget.businessId,
          customerId,
          'create',
        );
        if (mounted) await _showCredentials(credentials);
      }

      if (!mounted) return;

      Map<String, dynamic>? savedVehicle;
      final vehicleSaved = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => NewVehicleScreen(
            businessId: widget.businessId,
            customerId: customerId,
            onSaved: (vehicle) => savedVehicle = vehicle,
            initialVehicle: widget.initialVehicle,
          ),
        ),
      );

      if (!mounted) return;
      final vehicle = savedVehicle;
      if (!widget.returnCustomerId && vehicleSaved == true && vehicle != null) {
        try {
          await _offerNextAction(customerId, name, vehicle);
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Customer and vehicle saved. Open Jobs, Invoices, or Estimates to continue.'),
            ));
          }
        }
      }
      if (mounted) Navigator.pop(context, widget.returnCustomerId ? customerId : true);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _offerNextAction(
    String customerId, String name, Map<String, dynamic> vehicle,
  ) async {
    if (!const {'owner', 'manager', 'office'}.contains(widget.roleCode) ||
        !await CustomerWorkflowPreferences(widget.businessId).offerNextAction() ||
        !mounted) {
      return;
    }
    final action = await showDialog<_NextCustomerAction>(
      context: context,
      builder: (dialog) => BriskersDialog(
        title: 'Customer and vehicle saved',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (action, label, icon, color) in const [
              (_NextCustomerAction.job, 'New Job', Icons.build_outlined, BriskersColors.jobs),
              (_NextCustomerAction.invoice, 'New Invoice', Icons.receipt_long_outlined, BriskersColors.invoices),
              (_NextCustomerAction.estimate, 'New Estimate', Icons.description_outlined, BriskersColors.estimates),
            ])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(icon, color: color),
                title: Text(label),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(dialog, action),
              ),
          ],
        ),
        actions: [
          OutlinedButton(
            style: BriskersDialog.cancelStyle,
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Not Now'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == _NextCustomerAction.job) {
      await Navigator.push<bool>(context, MaterialPageRoute(
        builder: (_) => JobCreateScreen(
          businessId: widget.businessId,
          customerId: customerId,
          customerName: name,
          vehicles: [vehicle],
          roleCode: widget.roleCode,
        ),
      ));
      return;
    }
    final documentId = await Navigator.push<String>(context, MaterialPageRoute(
      builder: (_) => BlankInvoiceSetupScreen(
        businessId: widget.businessId,
        kind: action.name,
        initialCustomerId: customerId,
        initialCustomerName: name,
        initialVehicles: [vehicle],
        createLocally: true,
      ),
    ));
    if (!mounted || documentId == null || documentId.isEmpty) return;
    await Navigator.push<void>(context, MaterialPageRoute(
      builder: (_) => JobDocumentScreen(
        businessId: widget.businessId,
        roleCode: widget.roleCode,
        documentId: documentId,
        isOwner: widget.roleCode == 'owner',
        canManageExpenses: action == _NextCustomerAction.invoice,
        freshlyCreated: true,
        initialAction: 'edit',
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    const roundedInput = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(18)),
      borderSide: BorderSide(color: Color(0xFFB8C0CC)),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('New customer')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name *', border: roundedInput, enabledBorder: roundedInput, focusedBorder: roundedInput),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              const UsPhoneTextInputFormatter(),
            ],
            decoration: const InputDecoration(
              labelText: 'Phone',
              hintText: '504-555-1234',
              border: roundedInput,
              enabledBorder: roundedInput,
              focusedBorder: roundedInput,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Email', border: roundedInput, enabledBorder: roundedInput, focusedBorder: roundedInput),
          ),
          const SizedBox(height: 16),
          const Text(
            'Address',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _address1,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Street address',
              border: roundedInput,
              enabledBorder: roundedInput,
              focusedBorder: roundedInput,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _address2,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Address line 2',
              border: roundedInput,
              enabledBorder: roundedInput,
              focusedBorder: roundedInput,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _city,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'City',
              border: roundedInput,
              enabledBorder: roundedInput,
              focusedBorder: roundedInput,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _state,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'State',
                    border: roundedInput,
                    enabledBorder: roundedInput,
                    focusedBorder: roundedInput,
                  ),
                  items: usStateCodes
                      .map((state) => DropdownMenuItem(
                            value: state,
                            child: Text(state),
                          ))
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _state = value),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _zip,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'ZIP',
                    border: roundedInput,
                    enabledBorder: roundedInput,
                    focusedBorder: roundedInput,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Card(
            child: CheckboxListTile(
              value: _createOnlineAccount,
              onChanged: _busy
                  ? null
                  : (value) => setState(
                        () => _createOnlineAccount = value ?? false,
                      ),
              title: const Text('Create online customer account'),
              subtitle: const Text(
                'Creates the login now and generates a temporary random password.',
              ),
              secondary: const Icon(Icons.person_add_alt_1),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: BriskersColors.customers,
              foregroundColor: Colors.white,
              textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            onPressed: _busy ? null : _save,
            child: Text(_busy ? 'Saving...' : 'Save customer & add vehicle'),
          ),
        ],
      ),
    );
  }
}
