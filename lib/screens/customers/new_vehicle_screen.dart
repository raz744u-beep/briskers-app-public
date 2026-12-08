import 'package:flutter/material.dart';
import '../../core/briskers_colors.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/connection_mode.dart';
import '../../core/vehicle_options.dart';
import '../../services/offline_customer_vehicle_admin_service.dart';
import 'vin_scanner_screen.dart';

class NewVehicleScreen extends StatefulWidget {
  const NewVehicleScreen({
    super.key,
    required this.businessId,
    required this.customerId,
    this.vehicle,
    this.onSaved,
    this.initialVehicle,
  });

  final String businessId;
  final String customerId;
  final Map<String, dynamic>? vehicle;
  final ValueChanged<Map<String, dynamic>>? onSaved;
  final Map<String, dynamic>? initialVehicle;

  bool get isEditing => vehicle != null;

  @override
  State<NewVehicleScreen> createState() => _NewVehicleScreenState();
}

class _NewVehicleScreenState extends State<NewVehicleScreen> {
  static const _customYearOption = 'custom';

  final OfflineCustomerVehicleAdminService _offlineAdmin =
      OfflineCustomerVehicleAdminService();

  final _customYear = TextEditingController();
  final _model = TextEditingController();
  final _vin = TextEditingController();
  final _plate = TextEditingController();
  final _mileage = TextEditingController();
  final _color = TextEditingController();
  final _keyPassword = TextEditingController();

  late final List<int> _yearOptions;
  late final Map<String, String?> _initialFields;

  Map<String, String?> get _formFields => {
    'year': _year == _customYearOption ? _customYear.text : _year,
    'make': _make,
    'model': _model.text,
    'vin': _vin.text,
    'license_plate': _plate.text,
    'license_state': _licenseState,
    'mileage': _mileage.text,
    'color': _color.text,
    'key_password': _keyPassword.text,
  };
  String _year = '';
  String? _make;
  String? _licenseState;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _yearOptions = vehicleModelYears(DateTime.now());
    final vehicle = widget.vehicle ?? widget.initialVehicle;
    if (vehicle != null) {
      final existingYear = vehicle['year']?.toString().trim() ?? '';
      if (existingYear.isNotEmpty) {
        final parsedYear = int.tryParse(existingYear);
        if (parsedYear != null && _yearOptions.contains(parsedYear)) {
          _year = '$parsedYear';
        } else {
          _year = _customYearOption;
          _customYear.text = existingYear;
        }
      }
      _model.text = vehicle['model']?.toString() ?? '';
      _vin.text = vehicle['vin']?.toString() ?? '';
      _plate.text = vehicle['license_plate']?.toString() ?? '';
      _mileage.text = vehicle['mileage']?.toString() ?? '';
      _color.text = vehicle['color']?.toString() ?? '';
      _keyPassword.text = vehicle['key_password']?.toString() ?? '';

      final existingMake = vehicle['make']?.toString();
      if (existingMake != null && existingMake.trim().isNotEmpty) {
        _make = existingMake;
      }

      final existingState = vehicle['license_state']?.toString();
      if (existingState != null && existingState.trim().isNotEmpty) {
        _licenseState = existingState;
      }
    }
    _initialFields = _formFields;
  }

  @override
  void dispose() {
    _customYear.dispose();
    _model.dispose();
    _vin.dispose();
    _plate.dispose();
    _mileage.dispose();
    _color.dispose();
    _keyPassword.dispose();
    super.dispose();
  }

  Future<void> _scanVin() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const VinScannerScreen()),
    );
    if (value == null || !mounted) return;
    _vin.text = value;
    _vin.selection = TextSelection.collapsed(offset: _vin.text.length);
  }

  Future<void> _save() async {
    final changedFields = widget.isEditing
        ? _formFields.entries
              .where((entry) => entry.value != _initialFields[entry.key])
              .map((entry) => entry.key)
              .toSet()
        : null;
    if (changedFields?.isEmpty == true) {
      Navigator.pop(context, false);
      return;
    }
    final make = _make;
    final model = _model.text.trim();

    if (make == null || model.isEmpty) {
      setState(() => _error = 'Make and model are required.');
      return;
    }

    final customYearSelected = _year == _customYearOption;
    final year = int.tryParse(
      customYearSelected ? _customYear.text.trim() : _year,
    );
    if (customYearSelected && (changedFields?.contains('year') ?? true) &&
        (year == null || year < 1 || year > 9999)) {
      setState(() => _error = 'Enter a valid vehicle year.');
      return;
    }

    final mileage = _mileage.text.trim().isEmpty
        ? null
        : num.tryParse(_mileage.text.replaceAll(',', '').trim());
    if ((changedFields?.contains('mileage') ?? true) &&
        _mileage.text.trim().isNotEmpty &&
        (mileage == null || !mileage.isFinite || mileage < 0 ||
            mileage > 9999999 || mileage != mileage.roundToDouble())) {
      setState(() => _error = 'Enter valid mileage.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final params = (
        make: make,
        model: model,
        year: year,
        vin: _vin.text.trim().isEmpty ? null : normalizeVin(_vin.text),
        licensePlate: _plate.text.trim().isEmpty ? null : _plate.text.trim(),
        licenseState: _licenseState,
        mileage: mileage,
        color: _color.text.trim().isEmpty ? null : _color.text.trim(),
        keyPassword: _keyPassword.text.trim().isEmpty
            ? null
            : _keyPassword.text.trim(),
      );

      final vehicleId = await _offlineAdmin.queueVehicle(
        widget.businessId,
        widget.customerId,
        vehicleId:
            widget.isEditing ? widget.vehicle!['id']?.toString() : null,
        make: params.make,
        model: params.model,
        year: params.year,
        vin: params.vin,
        licensePlate: params.licensePlate,
        licenseState: params.licenseState,
        mileage: params.mileage,
        color: params.color,
        keyPassword: params.keyPassword,
        changedFields: changedFields,
        originalVehicle: widget.vehicle,
      );

      if (!BriskersConnectionModeController.instance.forceOffline) {
        try {
          await _offlineAdmin.flush(widget.businessId);
        } catch (_) {
          // The saved vehicle edit remains queued for the next sync.
        }
      }

      if (!mounted) return;
      widget.onSaved?.call({
        'id': vehicleId,
        'make': params.make,
        'model': params.model,
        'year': params.year,
        'vin': params.vin,
        'mileage': params.mileage,
      });
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isEditing ? 'Edit vehicle' : 'Add vehicle'),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16, 16, 16, 16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Row(
            children: [
              SizedBox(
                width: 110,
                child: DropdownButtonFormField<String>(
                  initialValue: _year.isEmpty ? null : _year,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Year'),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('None')),
                    for (final year in _yearOptions)
                      DropdownMenuItem(value: '$year', child: Text('$year')),
                    const DropdownMenuItem(
                      value: _customYearOption,
                      child: Text('Custom…'),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _year = value ?? ''),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _make,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Make *'),
                  items: [
                    for (final make in vehicleMakes)
                      DropdownMenuItem(value: make, child: Text(make)),
                    if (_initialFields['make'] case final make?
                        when !vehicleMakes.contains(make))
                      DropdownMenuItem(value: make, child: Text(make)),
                  ],
                  onChanged: _busy ? null : (value) => setState(() => _make = value),
                ),
              ),
            ],
          ),
          if (_year == _customYearOption) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _customYear,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              decoration: const InputDecoration(labelText: 'Custom year'),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _model,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Model *'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _vin,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            inputFormatters: const [VinTextInputFormatter()],
            decoration: InputDecoration(
              labelText: 'VIN',
              helperText: 'Photograph, scan the barcode, or type it manually',
              suffixIcon: IconButton(
                onPressed: _scanVin,
                tooltip: 'Capture VIN from photo or barcode',
                icon: const Icon(Icons.qr_code_scanner),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _plate,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'License plate'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _licenseState,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'State issued'),
                  items: [
                    for (final state in usStateCodes)
                      DropdownMenuItem(value: state, child: Text(state)),
                    if (_initialFields['license_state'] case final state?
                        when !usStateCodes.contains(state))
                      DropdownMenuItem(value: state, child: Text(state)),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _licenseState = value),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _mileage,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Current Miles (optional)',
              helperText: 'Known reading at registration. Updated after a verified repair.',
              suffixText: 'mi',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _color,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Color'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _keyPassword,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Key Password / Key Code',
              helperText: 'Internal shop information only',
              prefixIcon: Icon(Icons.key_outlined),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 18),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: BriskersColors.customerSave,
              foregroundColor: Colors.white,
            ),
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save),
            label: Text(widget.isEditing ? 'Save changes' : 'Save vehicle'),
          ),
        ],
      ),
    );
  }
}
