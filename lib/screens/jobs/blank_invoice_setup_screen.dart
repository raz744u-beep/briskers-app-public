import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../services/briskers_api.dart';
import '../../core/connection_mode.dart';
import '../../services/offline_document_draft_service.dart';
import '../../services/local_customer_repository.dart';
import '../../services/local_number_allocator.dart';
import '../../services/verified_local_conversion_repair.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/local_owner_authorization.dart';
import '../../local/local_database_provider.dart';
import '../payroll/approved_tasks_ui.dart';

class BlankInvoiceSetupScreen extends StatefulWidget {
  const BlankInvoiceSetupScreen({
    super.key,
    required this.businessId,
    this.kind = 'invoice',
    this.initialCustomerId,
    this.initialCustomerName,
    this.initialVehicles = const [],
    this.createLocally = false,
    this.localCustomers,
    this.api,
  });

  final String businessId;
  final String kind;
  final String? initialCustomerId;
  final String? initialCustomerName;
  final List<dynamic> initialVehicles;
  final bool createLocally;
  // Injectable for deterministic offline-first picker regression tests.
  final LocalCustomerRepository? localCustomers;
  final BriskersApi? api;

  @override
  State<BlankInvoiceSetupScreen> createState() =>
      _BlankInvoiceSetupScreenState();
}

class _BlankInvoiceSetupScreenState extends State<BlankInvoiceSetupScreen> {
  BriskersApi get _api => widget.api ?? const BriskersApi();
  OfflineDocumentDraftService get _offlineDrafts => OfflineDocumentDraftService();
  LocalCustomerRepository get _localCustomers =>
      widget.localCustomers ?? LocalCustomerRepository();
  final TextEditingController _customerSearch = TextEditingController();
  Timer? _searchDebounce;
  int _searchGeneration = 0;
  bool _searchingCustomers = false;
  bool _checkingUnsyncedCustomers = false;
  bool _customerCacheIncomplete = false;

  List<Map<String, dynamic>> _customers = const [];
  List<Map<String, dynamic>> _vehicles = const [];
  String? _customerId;
  String? _estimateCustomerName;
  String? _vehicleId;
  bool _loading = true;
  bool _loadingVehicles = false;
  bool _saving = false;
  String? _error;
  List<int> _availableInvoices = const [];
  List<int> _availableJobs = const [];
  int? _nextInvoiceNumber;
  int? _nextJobNumber;
  int? _reuseInvoice;
  int? _reuseJob;
  bool _loadingInvoiceNumbers = false;
  List<int> _availableEstimates = const [];
  int? _nextEstimateNumber;
  int? _reuseEstimate;

  Future<void> _loadAvailableNumbers() async {
    if (widget.kind != 'estimate' &&
        !BriskersConnectionModeController.instance.forceOffline) {
      return;
    }
    try {
      final numbers = LocalNumberAllocator(localDatabase);
      if (widget.kind == 'estimate') {
        final next = await numbers.nextNumber(widget.businessId, 'estimate');
        final available = (await numbers.availableNumbers(widget.businessId, 'estimate'))
            .where((number) => number != next).toList();
        if (!mounted) return;
        setState(() {
          _availableEstimates = available;
          _nextEstimateNumber = next;
          if (!available.contains(_reuseEstimate)) _reuseEstimate = null;
        });
        return;
      }
      final owner = await DeviceOwnerAuthorization.instance
          .isSavedOwner(widget.businessId);
      await VerifiedLocalConversionRepair(localDatabase).recoverReleasedNumbers(widget.businessId);
      final preview = await numbers.invoicePreview(widget.businessId);
      final invoices = preview.invoices;
      final jobs = preview.jobs;
      final nextInvoice = preview.nextInvoice;
      final nextJob = preview.nextJob;
      // A free suffix at the counter is automatically the next number.
      // Do not ask Owner to approve that as an older pool reuse.
      final reusableInvoices = invoices.where((n) => n != nextInvoice).toList();
      final reusableJobs = jobs.where((n) => n != nextJob).toList();
      if (!mounted) return;
      setState(() {
        _nextInvoiceNumber = nextInvoice;
        _nextJobNumber = nextJob;
        _availableInvoices = reusableInvoices;
        _availableJobs = reusableJobs;
        if (owner) {
          _reuseInvoice = reusableInvoices.firstOrNull;
          _reuseJob = reusableJobs.firstOrNull;
        }
      });
    } catch (_) {
      // A pool lookup must not prevent ordinary document creation.
    } finally {
      if (mounted && _loadingInvoiceNumbers) {
        setState(() => _loadingInvoiceNumbers = false);
      }
    }
  }

  Widget _numberChoice(String label, List<int> numbers, int? selected,
      ValueChanged<int?> onChanged, {bool job = false, bool estimate = false}) {
    final next = estimate ? _nextEstimateNumber : job ? _nextJobNumber : _nextInvoiceNumber;
    final prefix = estimate ? 'E-' : job ? 'J-' : '#';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DropdownButtonFormField<int>(
        key: ValueKey('$label-$selected'),
        initialValue: selected,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: estimate ? null : const OutlineInputBorder(),
          prefixIcon: estimate ? const Icon(Icons.receipt_long_outlined) : null,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14, vertical: 18,
          ),
        ),
        items: [
          DropdownMenuItem<int>(
            value: null,
            child: Text(next == null
                ? 'Use next number'
                : 'Next: $prefix$next'),
          ),
          for (final number in numbers)
            DropdownMenuItem<int>(
              value: number,
              child: Text('Reuse from pool: $prefix$number'),
            ),
        ],
        onChanged: _saving || _loadingInvoiceNumbers ? null : onChanged,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadingInvoiceNumbers = widget.kind == 'invoice' &&
        BriskersConnectionModeController.instance.forceOffline;
    unawaited(_loadAvailableNumbers());
    final selected = widget.initialCustomerId;
    if (selected != null) {
      _customerId = selected;
      _estimateCustomerName = widget.initialCustomerName ?? 'Customer';
      _customers = [
        <String, dynamic>{
          'id': selected,
          'display_name': widget.initialCustomerName ?? 'Customer',
        },
      ];
      _vehicles = widget.initialVehicles
          .whereType<Map>()
          .map((value) => Map<String, dynamic>.from(value))
          .toList();
      if (_vehicles.length == 1) {
        _vehicleId = _vehicles.first['id']?.toString();
      }
      // Some customer shortcuts supply an ID/name but not the vehicle list.
      // Required vehicle selection must not strand those shortcuts.
      if (_vehicles.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_loadVehicles(selected));
        });
      }
      _loading = false;
    } else {
      // Customer matches are only shown once a query is entered. Do not
      // load thousands of names before displaying the New Estimate form.
      _loading = false;
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _customerSearch.dispose();
    super.dispose();
  }

  void _onCustomerSearch(String _) {
    _searchDebounce?.cancel();
    // A new query invalidates all prior local and network search results.
    final generation = ++_searchGeneration;
    final term = _customerSearch.text.trim();
    setState(() {
      _customerId = null;
      _estimateCustomerName = null;
      _loadingVehicles = false;
      _vehicleId = null;
      _vehicles = const [];
      _customers = const [];
      _searchingCustomers = term.isNotEmpty;
      _checkingUnsyncedCustomers = false;
      _customerCacheIncomplete = false;
      _error = null;
    });
    if (term.isEmpty) {
      return;
    }
    // Local SQLite is the search source. No arbitrary 350ms delay before the
    // FIRST local result and no network request in the first-frame path.
    // The short coalescing window prevents queueing a DB scan on each key.
    _searchDebounce = Timer(
      const Duration(milliseconds: 60),
      () => unawaited(_loadCustomers(generation, term)),
    );
  }

  Future<void> _loadCustomers(int generation, String term) async {
    try {
      final localMatches = await _localCustomers.customers(
        widget.businessId, search: term, limit: 50,
      );
      if (!mounted || generation != _searchGeneration ||
          term != _customerSearch.text.trim()) {
        return;
      }
      setState(() {
        _customers = localMatches;
        _searchingCustomers = false;
      });
      // An exact local zero is definitive only AFTER this shop's customer
      // bootstrap completed. When incomplete, show the usable local result
      // first and try the network independently; never await it for display.
      if (localMatches.isNotEmpty) {
        return;
      }
      bool bootstrapped = false;
      try {
        bootstrapped = await _localCustomers.hasBootstrap(widget.businessId);
      } catch (_) {
        // Missing local scope is not proof that no customer exists.
      }
      if (!mounted || generation != _searchGeneration ||
          term != _customerSearch.text.trim()) {
        return;
      }
      if (bootstrapped) {
        return;
      }
      setState(() {
        _customerCacheIncomplete = true;
        _checkingUnsyncedCustomers =
            !BriskersConnectionModeController.instance.forceOffline;
      });
      if (_checkingUnsyncedCustomers) {
        unawaited(_searchUnsyncedCustomers(generation, term));
      }
    } catch (_) {
      if (!mounted || generation != _searchGeneration) {
        return;
      }
      setState(() {
        _searchingCustomers = false;
        _customerCacheIncomplete = true;
        _error = 'Saved customer search is unavailable. Check local sync.';
      });
    }
  }

  Future<void> _searchUnsyncedCustomers(int generation, String term) async {
    try {
      final rows = await _api.customers(
        widget.businessId, search: term, limit: 50,
      );
      if (!mounted || generation != _searchGeneration ||
          term != _customerSearch.text.trim() ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      setState(() {
        _customers = rows;
        _checkingUnsyncedCustomers = false;
      });
    } catch (_) {
      if (!mounted || generation != _searchGeneration) {
        return;
      }
      // Local selection remains available. Remote outages are informational,
      // not a reason to hold the picker on a spinner.
      setState(() => _checkingUnsyncedCustomers = false);
    }
  }

  Future<void> _loadVehicles(String customerId) async {
    setState(() {
      _loadingVehicles = true;
      _vehicles = const [];
      _vehicleId = null;
      _error = null;
    });

    try {
      final localDetail = await _localCustomers.customerDetail(
        widget.businessId, customerId,
      );
      final detail = localDetail != null ||
              BriskersConnectionModeController.instance.forceOffline
          ? localDetail
          : await _api.customerDetail(widget.businessId, customerId);
      final vehicles = List<dynamic>.from(detail?['vehicles'] ?? const [])
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .toList();
      if (!mounted || _customerId != customerId) return;
      setState(() {
        _vehicles = vehicles;
        if (_vehicles.length == 1) {
          _vehicleId = _vehicles.first['id']?.toString();
        }
        _loadingVehicles = false;
      });
    } catch (error) {
      if (!mounted || _customerId != customerId) return;
      setState(() {
        _loadingVehicles = false;
        _error = error.toString();
      });
    }
  }

  String _vehicleName(Map<String, dynamic> vehicle) {
    return <String>[
      if (vehicle['year'] != null) vehicle['year'].toString(),
      vehicle['make']?.toString().trim() ?? '',
      vehicle['model']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
  }

  Future<void> _create() async {
    final customerId = _customerId;
    if (customerId == null || customerId.isEmpty) {
      setState(() => _error = 'Select a customer.');
      return;
    }
    if (_vehicleId == null || _vehicleId!.isEmpty ||
        !_vehicles.any((v) => v['id']?.toString() == _vehicleId)) {
      setState(() => _error = 'Select a vehicle before creating the document.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final isEstimate=widget.kind=='estimate';
      LocalOwnerGrant? reuseGrant;
      if (isEstimate ? _reuseEstimate != null : _reuseInvoice != null || _reuseJob != null) {
        if (!isEstimate && !BriskersConnectionModeController.instance.forceOffline) {
          throw StateError('Keep Force Offline enabled to use the local number pool.');
        }
        reuseGrant = await DeviceOwnerAuthorization.instance.authority
            .authorizeLocal(widget.businessId);
        if (!mounted) return;
        if (!isEstimate && !BriskersConnectionModeController.instance.forceOffline) {
          throw StateError('Keep Force Offline enabled to use the local number pool.');
        }
      }
      final invoiceId = isEstimate
          ? await _offlineDrafts.createStandaloneEstimate(
                  widget.businessId,
                  reuseEstimateNumber: _reuseEstimate,
                  reuseGrant: reuseGrant,
                  customerId: customerId,
                  customerName: _estimateCustomerName ?? 'Customer',
                  vehicleId: _vehicleId,
                  vehicleLabel: _vehicles.where((v) =>
                      v['id']?.toString() == _vehicleId).map(_vehicleName).firstOrNull,
                )
          : widget.createLocally || BriskersConnectionModeController.instance.forceOffline
          ? await _offlineDrafts.createQuickInvoice(
              widget.businessId,
              reuseInvoiceNumber: _reuseInvoice,
              reuseJobNumber: _reuseJob,
              reuseGrant: reuseGrant,
              customerId: customerId,
              customerName: widget.initialCustomerName ??
                  _customers.where((row) => row['id']?.toString() == customerId)
                      .map((row) => row['display_name']?.toString() ??
                          row['name']?.toString() ?? 'Customer')
                      .firstOrNull ?? 'Customer',
              vehicleId: _vehicleId,
              vehicleLabel: _vehicles.where((v) => v['id']?.toString() == _vehicleId)
                  .map(_vehicleName).firstOrNull,
            )
          : await _api.createQuickInvoice(
              widget.businessId,
              customerId: customerId,
              vehicleId: _vehicleId,
            );
      if (!mounted) return;
      Navigator.pop<String>(context, invoiceId);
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
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final estimate = widget.kind == 'estimate';
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const accent = BriskersColors.estimateAction;
    final ink = theme.brightness == Brightness.dark ? colors.onSurface : accent;
    final selectedStyle = theme.textTheme.bodyLarge?.copyWith(
      color: colors.onSurface,
      fontWeight: FontWeight.w700,
    );
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colors.outlineVariant),
    );

    final form = ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            widget.kind=='estimate'
                ? 'Choose a customer and vehicle. A job is created when the estimate is converted to an invoice.'
                : 'Choose a customer and vehicle. Both are required before adding parts, labor, and other invoice items.',
            style: const TextStyle(color: Color(0xFF667085)),
          ),
          const SizedBox(height: 16),
          if (widget.initialCustomerId == null) ...[
            TextField(
              controller: _customerSearch,
              style: estimate && _customerId != null ? selectedStyle : null,
              enabled: !_saving,
              onChanged: _onCustomerSearch,
              decoration: InputDecoration(
                labelText: 'Customer',
                hintText: 'Start typing name, phone, or email',
                prefixIcon: Icon(estimate && _customerId != null
                    ? Icons.check_circle_outline : Icons.search),
                suffixIcon: _customerSearch.text.isEmpty ? null
                    : IconButton(
                        tooltip: 'Clear customer',
                        onPressed: () {
                          _customerSearch.clear();
                          _onCustomerSearch('');
                        },
                        icon: const Icon(Icons.close),
                      ),
              ),
            ),
            if (_searchingCustomers) const LinearProgressIndicator(),
            if (!_searchingCustomers && _customerId == null &&
                _customerSearch.text.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: _customers.isEmpty
                    ? Text(_checkingUnsyncedCustomers
                        ? 'Checking customers not yet downloaded…'
                        : _customerCacheIncomplete
                            ? 'No saved matches. Customer sync needs attention.'
                            : 'No matching customers.')
                    : ListView.builder(
                        shrinkWrap: true,
                        primary: false,
                        itemCount: _customers.length,
                        itemBuilder: (context, index) {
                          final customer = _customers[index];
                          final id = customer['id']?.toString() ?? '';
                          final name = customer['display_name']?.toString() ??
                              customer['name']?.toString() ?? 'Customer';
                          void select() {
                            if (estimate) {
                              FocusScope.of(context).unfocus();
                              ++_searchGeneration;
                            }
                            setState(() {
                              _customerId = id;
                              _customerSearch.text = name;
                              if (estimate) _estimateCustomerName = name;
                            });
                            _loadVehicles(id);
                          }

                          final onTap = _saving || id.isEmpty ? null : select;
                          if (!estimate) return ListTile(title: Text(name), onTap: onTap);
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Material(
                              color: Color.alphaBlend(accent.withValues(alpha: .13), colors.surface),
                              borderRadius: BorderRadius.circular(12),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                children: [
                                  ListTile(
                                    minTileHeight: 64,
                                    leading: CircleAvatar(
                                      backgroundColor: accent.withValues(alpha: .13),
                                      foregroundColor: ink,
                                      child: const Icon(Icons.person_outline),
                                    ),
                                    title: Text(name, style: selectedStyle?.copyWith(fontSize: 18)),
                                    trailing: Icon(Icons.chevron_right, color: ink),
                                    onTap: onTap,
                                  ),
                                  const Positioned(
                                    left: 0, top: 8, bottom: 8, width: 4,
                                    child: IgnorePointer(child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: BriskersColors.estimates,
                                        borderRadius: BorderRadius.all(Radius.circular(4)),
                                      ),
                                    )),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
          ] else if (estimate)
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Customer',
                prefixIcon: Icon(Icons.check_circle_outline),
              ),
              child: Text(_estimateCustomerName ?? 'Customer', style: selectedStyle),
            )
          else
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('Customer'),
              subtitle: Text(widget.initialCustomerName ?? 'Customer'),
            ),
          const SizedBox(height: 12),
          if (_loadingVehicles)
            const LinearProgressIndicator()
          else
            DropdownButtonFormField<String?>(
              key: ValueKey(_customerId),
              initialValue: _vehicleId,
              isExpanded: true,
              style: estimate ? selectedStyle : null,
              decoration: const InputDecoration(
                labelText: 'Vehicle',
                prefixIcon: Icon(Icons.directions_car_outlined),
              ),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(estimate ? 'Select a vehicle' : 'No vehicle selected'),
                ),
                ..._vehicles.map(
                  (vehicle) => DropdownMenuItem<String?>(
                    value: vehicle['id']?.toString(),
                    child: Text(
                      _vehicleName(vehicle),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _vehicleId = value),
            ),
          if (_customerId != null && _vehicles.isEmpty && !_loadingVehicles)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('No saved vehicle for this customer. Add the vehicle to the customer profile before creating this document.'),
            ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (widget.kind == 'estimate' && _nextEstimateNumber != null)
            _numberChoice('Estimate number', _availableEstimates, _reuseEstimate,
              (value) => setState(() => _reuseEstimate = value), estimate: true),
          if (widget.kind == 'invoice' &&
              BriskersConnectionModeController.instance.forceOffline) ...[
            const SizedBox(height: 18),
            const Text('Invoice and job numbers',
              style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text('The Owner can reuse a released number or choose the next number.'),
            _numberChoice('Invoice number', _availableInvoices, _reuseInvoice,
              (value) => setState(() => _reuseInvoice = value)),
            _numberChoice('Job number', _availableJobs, _reuseJob,
              (value) => setState(() => _reuseJob = value), job: true),
          ],
          const SizedBox(height: 22),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: estimate ? accent : BriskersColors.invoices,
              foregroundColor: estimate ? Colors.white : null,
              minimumSize: estimate ? const Size(0, 50) : null,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: _saving || _loadingVehicles || _loadingInvoiceNumbers ||
                    _customerId == null ||
                    _vehicleId == null || _vehicleId!.isEmpty
                ? null : _create,
            icon: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.receipt_long_outlined),
            label: Text(widget.kind=='estimate'
                ? 'Create Estimate & Add Items' : 'Create Invoice & Add Items'),
          ),
        ],
    );
    return Scaffold(
      appBar: estimate
          ? const ApprovedTasksHeader(title: 'New Estimate', titleMaxLines: 2)
          : AppBar(
              backgroundColor: BriskersColors.invoices.withValues(alpha: .10),
              title: const Text('New Invoice'),
            ),
      body: estimate ? Theme(
        data: theme.copyWith(
          inputDecorationTheme: InputDecorationThemeData(
            filled: true,
            fillColor: colors.surface,
            prefixIconColor: ink,
            border: fieldBorder,
            enabledBorder: fieldBorder,
            focusedBorder: fieldBorder.copyWith(
              borderSide: BorderSide(color: ink, width: 2),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          ),
        ),
        child: SafeArea(top: false, child: form),
      ) : form,
    );
  }
}
