import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';

import '../../core/module_modal_theme.dart';

import '../../core/formatters.dart';
import '../../core/briskers_colors.dart';
import '../../core/appointment_action_policy.dart';
import '../../core/appointment_shop_time.dart';
import '../../core/connection_mode.dart';
import '../../core/briskers_i18n.dart';
import '../../services/appointment_sync_service.dart';
import '../../services/appointment_workflow_preferences.dart';
import '../../services/local_customer_repository.dart';
import '../../services/briskers_api.dart';
import '../../services/offline_job_admin_service.dart';
import '../../services/employee_nickname_store.dart';
import '../../core/employee_role_style.dart';
import '../../services/website_appointment_inbox.dart';
import '../../services/website_request_save.dart';
import '../../services/email_draft_templates.dart';
import '../../widgets/briskers_dialog.dart';
import 'website_request_customer_dialog.dart';

class AppointmentManageScreen extends StatefulWidget {
  const AppointmentManageScreen({
    super.key,
    required this.businessId,
    this.appointment,
    this.isOwner = false,
    this.localCustomers,
    this.api,
    this.websiteRequest,
    this.onViewSchedule,
  });

  final String businessId;
  final Map<String, dynamic>? appointment;
  final bool isOwner;
  // Optional test seams; production always uses its local cache and API.
  final LocalCustomerRepository? localCustomers;
  final BriskersApi? api;
  final WebsiteAppointmentRequest? websiteRequest;
  final ValueChanged<DateTime>? onViewSchedule;

  @override
  State<AppointmentManageScreen> createState() =>
      _AppointmentManageScreenState();
}

class _AppointmentManageScreenState extends State<AppointmentManageScreen> {
  BriskersApi get _api => widget.api ?? const BriskersApi();
  OfflineJobAdminService get _offlineEmployees => OfflineJobAdminService(api: _api);
  late final AppointmentSyncService _sync = AppointmentSyncService();
  LocalCustomerRepository get _localCustomers =>
      widget.localCustomers ?? LocalCustomerRepository();
  bool get _pendingCreate => widget.appointment?['id']
          ?.toString().startsWith('local-appointment-') == true;
  // Existing appointments are always edited locally first in Auto mode too.
  bool get _offlineEditing => _editing;

  final _title = TextEditingController(text: 'Service appointment');
  final _description = TextEditingController();
  final _customerSearch = TextEditingController();
  Timer? _customerDebounce;
  int _customerSearchEpoch = 0;
  bool _customerSearching = false;
  bool _loadingVehicles = false;

  List<Map<String, dynamic>> _customers = const [];
  List<Map<String, dynamic>> _vehicles = const [];
  List<Map<String, dynamic>> _employees = const [];

  String? _customerId;
  String? _vehicleId;
  String? _employeeId;
  late DateTime _startsAt;
  int _durationMinutes = 60;
  bool _saving = false;
  bool _dateChosen = false;
  bool _timeChosen = false;
  String? _error;

  tz.TZDateTime _shopTime(DateTime date, [int minute = 0]) =>
      tz.TZDateTime(appointmentShopZone, date.year, date.month, date.day,
          minute ~/ 60, minute % 60);

  DateTime get _shopNow => tz.TZDateTime.now(appointmentShopZone);

  bool _validWebsiteSlot(DateTime start, DateTime now) {
    final minute = start.hour * 60 + start.minute;
    return start.weekday <= DateTime.friday && start.isAfter(now) &&
        minute >= 8 * 60 + 30 && minute + _durationMinutes <= 17 * 60;
  }

  DateTime _firstWebsiteSlot(DateTime date) {
    final now = _shopNow;
    var day = _shopTime(date);
    while (true) {
      for (var minute = 8 * 60 + 30; minute + _durationMinutes <= 17 * 60; minute += 15) {
        final slot = _shopTime(day, minute);
        if (_validWebsiteSlot(slot, now)) return slot;
      }
      day = tz.TZDateTime(appointmentShopZone, day.year, day.month, day.day + 1);
    }
  }

  bool get _editing => widget.appointment != null;

  @override
  void initState() {
    super.initState();
    final appointment = widget.appointment;
    final parsedStart =
        DateTime.tryParse(appointment?['starts_at']?.toString() ?? '');
    final parsedEnd =
        DateTime.tryParse(appointment?['ends_at']?.toString() ?? '');
    final now = DateTime.now();
    _startsAt = parsedStart?.toLocal() ??
        DateTime(now.year, now.month, now.day, now.hour + 1);
    if (parsedStart != null && parsedEnd != null) {
      final minutes = parsedEnd.difference(parsedStart).inMinutes;
      if ([30, 60, 90, 120, 180].contains(minutes)) {
        _durationMinutes = minutes;
      }
    }
    if (appointment != null) {
      _customerId = appointment['customer_id']?.toString();
      _vehicleId = appointment['vehicle_id']?.toString();
      _employeeId = appointment['employee_id']?.toString();
      _title.text = appointment['title']?.toString() ?? 'Service appointment';
      _description.text = appointment['description']?.toString() ?? '';
      _customerSearch.text = appointment['customer']?.toString() ??
          appointment['customer_name']?.toString() ?? '';
    } else if (widget.websiteRequest case final request?) {
      _description.text = request.serviceNeeded;
      final preferredDate = DateTime.tryParse(request.requestedDate);
      final preferredTime = RegExp(r'^(\d{1,2}):(\d{2})\s*([ap]m)?$', caseSensitive: false)
          .firstMatch(request.requestedTime.trim());
      final now = _shopNow;
      var date = preferredDate ?? now;
      if (_shopTime(date).isBefore(_shopTime(now))) date = now;
      _startsAt = _firstWebsiteSlot(date);
      var preferredAccepted = false;
      if (preferredDate != null && preferredTime != null) {
        final rawHour = int.parse(preferredTime[1]!);
        final minute = int.parse(preferredTime[2]!);
        final period = preferredTime[3]?.toLowerCase();
        final hour = period == null ? rawHour : rawHour % 12 + (period == 'pm' ? 12 : 0);
        if (minute < 60 && (period == null ? rawHour < 24 : rawHour >= 1 && rawHour <= 12)) {
          final preferred = _shopTime(preferredDate, hour * 60 + minute);
          if (_validWebsiteSlot(preferred, now)) {
            _startsAt = preferred;
            preferredAccepted = true;
          }
        }
      }
      _dateChosen = _timeChosen = true;
      if (request.requestedTime.isNotEmpty && !preferredAccepted) {
        _error = 'Review the suggested time. It may differ from the customer’s request.';
      }
    }
    _load();
  }

  @override
  void dispose() {
    _customerDebounce?.cancel();
    _customerSearchEpoch++;
    _customerSearch.dispose();
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  // New appointment must open immediately. Never hydrate 2,799 customers
  // or wait for employee/network requests just to display the form.
  void _load() {
    final item = widget.appointment ?? const <String, dynamic>{};
    if (_employeeId != null) {
      _employees = [{
        'id': _employeeId,
        'name': item['mechanic'] ?? 'Assigned',
        'position_name': 'Employee',
      }];
    }
    if (_editing && item['job_id'] != null && _vehicleId != null) {
      _vehicles = [{
        'id': _vehicleId, 'year': item['vehicle_year'],
        'make': item['vehicle_make'], 'model': item['vehicle_model'],
      }];
    } else if (_customerId != null) {
      unawaited(_loadVehiclesForCustomer(_customerId!));
    }
    // The loader reads the saved mechanic list first in every mode.
    unawaited(_loadEmployeesInBackground());
  }

  Future<void> _loadEmployeesInBackground() async {
    try {
      var rows = await _offlineEmployees.cachedEmployees(widget.businessId);
      if (rows.isNotEmpty && mounted) {
        final selected = _employeeId;
        if (selected != null &&
            !rows.any((row) => row['id']?.toString() == selected)) {
          rows = [...rows, ..._employees.where(
            (row) => row['id']?.toString() == selected,
          )];
        }
        setState(() => _employees = rows);
      }
      if (BriskersConnectionModeController.instance.forceOffline) return;
      rows = await _offlineEmployees.refreshEmployees(widget.businessId)
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      final selected = _employeeId;
      if (selected != null &&
          !rows.any((row) => row['id']?.toString() == selected)) {
        rows.addAll(_employees.where(
          (row) => row['id']?.toString() == selected));
      }
      setState(() => _employees = rows);
    } catch (_) {
      // A failed optional mechanic refresh never blocks editing.
    }
  }

  void _onCustomerSearchChanged(String value) {
    _customerDebounce?.cancel();
    final generation = ++_customerSearchEpoch;
    final query = value.trim();
    setState(() {
      _customerId = null;
      _vehicleId = null;
      _vehicles = const [];
      _customers = const [];
      _customerSearching = query.isNotEmpty;
      _error = null;
    });
    if (query.isEmpty) return;
    _customerDebounce = Timer(const Duration(milliseconds: 60), () {
      unawaited(_searchCustomers(generation, query));
    });
  }

  Future<void> _searchCustomers(int generation, String query) async {
    bool current() => mounted && generation == _customerSearchEpoch &&
        _customerSearch.text.trim() == query && _customerId == null;
    try {
      // Limit results and never read the entire shop customer table.
      final local = await _localCustomers.customers(
        widget.businessId, search: query, limit: 40);
      if (!current()) return;
      setState(() {
        _customers = local;
        _customerSearching = false;
      });
      if (local.isNotEmpty ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      // A missing local result is definitive only after customer bootstrap.
      if (await _localCustomers.hasBootstrap(widget.businessId)) return;
      if (!current()) return;
      final remote = await _api.customers(
        widget.businessId, search: query, limit: 40)
          .timeout(const Duration(seconds: 8));
      if (!current() ||
          BriskersConnectionModeController.instance.forceOffline) {
        return;
      }
      setState(() => _customers = remote);
    } catch (_) {
      if (current()) setState(() => _customerSearching = false);
    }
  }

  void _selectCustomer(Map<String, dynamic> customer) {
    final id = customer['id']?.toString() ?? '';
    if (id.isEmpty) return;
    final name = customer['display_name']?.toString() ??
        customer['name']?.toString() ?? 'Customer';
    _customerDebounce?.cancel();
    _customerSearchEpoch++;
    setState(() {
      _customerId = id;
      _customerSearch.text = name;
      _customers = const [];
      _customerSearching = false;
      _vehicleId = null;
      _vehicles = const [];
    });
    unawaited(_loadVehiclesForCustomer(id));
  }

  Future<void> _loadVehiclesForCustomer(String customerId) async {
    if (!mounted || _customerId != customerId) return;
    setState(() => _loadingVehicles = true);
    try {
      final local = await _localCustomers.customerDetail(
        widget.businessId, customerId);
      // Local-first: network fetch only when this customer's detail is missing.
      final detail = local ?? (BriskersConnectionModeController.instance.forceOffline
          ? null : await _api.customerDetail(widget.businessId, customerId)
              .timeout(const Duration(seconds: 8)));
      if (!mounted || _customerId != customerId) return;
      final vehicles = List<dynamic>.from(detail?['vehicles'] ?? const [])
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw)).toList();
      setState(() {
        _vehicles = vehicles;
        if (!vehicles.any((row) => row['id']?.toString() == _vehicleId)) {
          _vehicleId = vehicles.length == 1
              ? vehicles.single['id']?.toString() : null;
        }
      });
    } catch (_) {
      // Keep the form, customer selection and any saved vehicle usable.
    } finally {
      if (mounted && _customerId == customerId) {
        setState(() => _loadingVehicles = false);
      }
    }
  }

  String _vehicleName(Map<String, dynamic> vehicle) {
    return <String>[
      if (vehicle['year'] != null) '${vehicle['year']}',
      '${vehicle['make'] ?? ''}'.trim(),
      '${vehicle['model'] ?? ''}'.trim(),
    ].where((part) => part.isNotEmpty).join(' ');
  }

  // Both calendar taps and typed entry must commit the SAME appointment date.
  // Normalize to calendar-only values, leaving the appointment time unchanged.
  Future<void> _pickDate({
    DatePickerEntryMode entryMode = DatePickerEntryMode.calendar,
  }) async {
    final website = widget.websiteRequest != null;
    final today = DateUtils.dateOnly(website ? _shopNow : DateTime.now());
    bool selectable(DateTime day) => _validWebsiteSlot(
      _shopTime(day, 17 * 60 - _durationMinutes), _shopNow,
    );
    final initial = website && !selectable(_startsAt)
        ? _firstWebsiteSlot(today)
        : _startsAt;
    final date = await showDatePicker(
      context: context,
      initialDate: DateUtils.dateOnly(initial),
      firstDate: website ? today : DateUtils.dateOnly(today.subtract(const Duration(days: 3650))),
      selectableDayPredicate: website ? selectable : null,
      lastDate: DateUtils.dateOnly(today.add(const Duration(days: 3650))),
      initialEntryMode: entryMode,
      helpText: 'Select appointment date',
    );
    if (date == null || !mounted) return;
    setState(() {
      _dateChosen = true;
      if (website) {
        final slot = _shopTime(date, _startsAt.hour * 60 + _startsAt.minute);
        _startsAt = _validWebsiteSlot(slot, _shopNow) ? slot : _firstWebsiteSlot(date);
        return;
      }
      _startsAt = DateTime(
        date.year,
        date.month,
        date.day,
        _startsAt.hour,
        _startsAt.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    if (widget.websiteRequest != null) {
      final now = _shopNow;
      final slots = [
        for (var minute = 8 * 60 + 30; minute + _durationMinutes <= 17 * 60; minute += 15)
          if (_validWebsiteSlot(_shopTime(_startsAt, minute), now)) _shopTime(_startsAt, minute),
      ];
      final slot = await showModuleDialog<DateTime>(
        context: context,
        accent: BriskersColors.appointments,
        builder: (context) => SimpleDialog(
          title: const Text('Select appointment time'),
          children: [
            for (final slot in slots)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, slot),
                child: Text(DateFormat.jm().format(slot)),
              ),
            if (slots.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Choose another date for available working hours.'),
              ),
          ],
        ),
      );
      if (slot != null && mounted) {
        setState(() {
          _startsAt = slot;
          _timeChosen = true;
        });
      }
      return;
    }

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_startsAt),
    );
    if (time == null || !mounted) return;
    setState(() {
      _timeChosen = true;
      _startsAt = DateTime(
        _startsAt.year,
        _startsAt.month,
        _startsAt.day,
        time.hour,
        time.minute,
      );
    });
  }

  Future<void> _showBookingMessage(String recipient, String bookedTime) async {
    final template = await EmailDraftTemplates.load(widget.businessId, appointment: true)
        .catchError((Object _) => const EmailDraftTemplates(
          subject: EmailDraftTemplates.appointmentSubject,
          body: EmailDraftTemplates.appointmentBody,
        ));
    if (!mounted) return;
    String render(String text) => text.replaceAll('{appointmentDateTime}', bookedTime);
    await showModuleDialog<void>(
      context: context,
      accent: BriskersColors.appointments,
      builder: (_) => _BookingMessageDialog(
        bookedTime: bookedTime,
        recipient: recipient,
        subject: render(template.subject),
        draft: render(template.body),
      ),
    );
  }

  Future<void> _showBookingComplete({
    required DateTime shopStart,
    required String bookedTime,
    required String customer,
    required String vehicle,
  }) async {
    final onViewSchedule = widget.onViewSchedule;
    final openAutomatically = onViewSchedule != null &&
        await AppointmentWorkflowPreferences(widget.businessId)
            .openScheduleAfterBooking().catchError((Object _) => false);
    if (!mounted) return;
    final savedStatus = BriskersConnectionModeController.instance.forceOffline
        ? 'Saved on this device · Sync pending'
        : 'Saved on this device';
    final viewSchedule = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => BriskersDialog(
        title: 'Appointment booked',
        icon: Icons.event_available_outlined,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(customer, style: const TextStyle(fontWeight: FontWeight.w700)),
            if (vehicle.isNotEmpty) Text(vehicle),
            const SizedBox(height: 10),
            Text('$bookedTime Central Time'),
            const SizedBox(height: 8),
            Text(savedStatus),
          ],
        ),
        actions: [
          if (onViewSchedule != null)
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: BriskersColors.appointments),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('View in Schedule'),
            ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: BriskersColors.appointments,
              foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Done'),
          ),
        ],
      ),
    );
    if (mounted && (viewSchedule == true || openAutomatically)) {
      onViewSchedule?.call(shopStart);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (widget.websiteRequest != null &&
        (!_dateChosen || !_timeChosen || !_validWebsiteSlot(_startsAt, _shopNow))) {
      setState(() => _error = 'Choose a future time Monday–Friday, 8:30 AM–5:00 PM. The appointment must end by 5:00 PM.');
      return;
    }
    if (_editing && !AppointmentActionPolicy.canEdit(
      canManage: true,
      isOwner: widget.isOwner,
      linkedJob: widget.appointment?['job_id'] != null,
      status: widget.appointment?['status']?.toString() ?? '',
      conflict: widget.appointment?['sync_state'] == 'conflict',
    )) {
      setState(() => _error = 'This appointment cannot be edited with your permissions.');
      return;
    }
    final customerId = _customerId;
    final title = _title.text.trim();
    if (customerId == null && widget.websiteRequest == null) {
      setState(() => _error = 'Customer is required.');
      return;
    }
    if (title.isEmpty) {
      setState(() => _error = 'Appointment title is required.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final startsAt = _startsAt;
      final endsAt = startsAt.add(Duration(minutes: _durationMinutes));
      final shopStart = appointmentShopTime(startsAt);
      final bookedTime = DateFormat.yMMMMEEEEd().add_jm().format(shopStart);
      var bookedCustomer = _customerSearch.text.trim();
      final selectedVehicle = _vehicles.where((row) => row['id'] == _vehicleId).firstOrNull;
      var bookedVehicle = selectedVehicle == null ? '' : _vehicleName(selectedVehicle);
      if (widget.websiteRequest case final request?) {
        final saved = await confirmWebsiteRequestCustomer(context,
          WebsiteRequestSave(widget.businessId, request, saveCustomerComplaint: true),
          action: 'Book appointment',
          write: (customer, name, vehicle, label) async {
            await _sync.queueCreate(widget.businessId,
              customerId: customer, vehicleId: vehicle, title: title,
              description: _description.text.trim(),
              startsAt: startsAt, endsAt: endsAt, employeeId: _employeeId,
              websiteBookingOperationId: request.bookingOperationId,
            );
            bookedCustomer = name;
            bookedVehicle = label;
          },
        );
        if (!saved || !mounted) return;
        await _showBookingMessage(request.email, bookedTime);
      } else if (!_editing) {
        await _sync.queueCreate(widget.businessId,
          customerId: customerId!,vehicleId: _vehicleId,
          title: title,
          description: _description.text.trim().isEmpty
              ? null : _description.text.trim(),
          startsAt: startsAt,endsAt: endsAt,employeeId: _employeeId,
        );
      } else if (_offlineEditing) {
        if (_pendingCreate && (customerId != widget.appointment!['customer_id']?.toString() ||
            _vehicleId != widget.appointment!['vehicle_id']?.toString())) {
          await _sync.reassignPendingCreate(widget.businessId,
            widget.appointment!['id'].toString(),
            customerId: customerId!,vehicleId: _vehicleId);
        }
        await _sync.queueEdit(
          widget.businessId, widget.appointment!['id'].toString(),
          title: title,
          description: _description.text.trim().isEmpty ? null : _description.text.trim(),
          startsAt: startsAt, endsAt: endsAt,
          employeeId: _employeeId,
          customerId: _pendingCreate ? null : customerId,
          vehicleId: _vehicleId,
          isOwner: widget.isOwner,
        );
      } else if (_editing) {
        await _api.updateAppointment(
          widget.businessId,
          widget.appointment!['id'].toString(),
          customerId: customerId!,
          vehicleId: _vehicleId,
          title: title,
          description:
              _description.text.trim().isEmpty ? null : _description.text.trim(),
          startsAt: startsAt,
          endsAt: endsAt,
          employeeId: _employeeId,
        );
      }
      if (!_editing && mounted) {
        await _showBookingComplete(
          shopStart: shopStart, bookedTime: bookedTime,
          customer: bookedCustomer, vehicle: bookedVehicle,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: BriskersColors.appointments.withValues(alpha: 0.10),
        title: Text(_editing ? 'Edit appointment' : 'Add appointment'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.websiteRequest case final request?)
            ListTile(title: Text(request.name), subtitle: Text(request.vehicle))
          else if (_editing && widget.appointment?['job_id'] != null)
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(_customerSearch.text.isEmpty
                  ? 'Customer' : _customerSearch.text),
              subtitle: const Text('Customer (linked to Job)'),
            )
          else ...[
            TextField(
              key: const ValueKey('appointment-customer-search'),
              controller: _customerSearch,
              onChanged: _onCustomerSearchChanged,
              decoration: InputDecoration(
                labelText: 'Customer',
                hintText: 'Search name, phone, or email',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _customerSearch.text.isEmpty ? null : IconButton(
                  key: const ValueKey('appointment-customer-clear'),
                  tooltip: 'Clear customer',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    _customerSearch.clear();
                    _onCustomerSearchChanged('');
                  },
                ),
                border: const OutlineInputBorder(),
              ),
            ),
            if (_customerSearching) const LinearProgressIndicator(),
            if (_customerId == null && _customerSearch.text.trim().isNotEmpty &&
                !_customerSearching)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 250),
                child: _customers.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('No matching saved customers.'),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: _customers.length,
                        itemBuilder: (context, index) {
                          final customer = _customers[index];
                          final label = customer['display_name']?.toString() ??
                              customer['name']?.toString() ?? 'Customer';
                          return ListTile(
                            key: ValueKey('appointment-customer-$index'),
                            title: Text(label),
                            onTap: () => _selectCustomer(customer),
                          );
                        },
                      ),
              ),
          ],
          const SizedBox(height: 12),
          if (widget.websiteRequest == null) ...[
          if (_loadingVehicles) const LinearProgressIndicator(),
          DropdownButtonFormField<String?>(
            key: ValueKey('vehicle-$_customerId-$_vehicleId'),
            initialValue: _vehicleId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Vehicle',
              prefixIcon: Icon(
                Icons.directions_car_outlined,
                color: BriskersColors.vehicles,
              ),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('No vehicle selected'),
              ),
              ..._vehicles.map(
                (vehicle) => DropdownMenuItem<String?>(
                  value: vehicle['id']?.toString(),
                  child: Text(
                    _vehicleName(vehicle),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            onChanged: _loadingVehicles ||
                    (_editing && widget.appointment?['job_id'] != null)
                ? null : (value) => setState(() => _vehicleId = value),
          ),
          const SizedBox(height: 12),
          ],
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Appointment title',
              prefixIcon: Icon(
                Icons.calendar_month_outlined,
                color: BriskersColors.appointments,
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            inputFormatters: const [FirstLetterCapitalizationFormatter()],
            controller: _description,
            minLines: 3,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Customer complaint / requested work',
              alignLabelWithHint: true,
            ),
          ),
          if (widget.websiteRequest case final request?) ...[
            if (request.preference.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('websiteRequestPreferredTime')),
                subtitle: Text(request.preference),
              ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _pickDate(),
                  icon: const Icon(Icons.event_outlined),
                  label: Text(widget.websiteRequest != null && !_dateChosen
                      ? tr('websiteRequestChooseDate')
                      : DateFormat('EEE, MMM d').format(_startsAt)),
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                key: const ValueKey('appointment-date-type'),
                onPressed: () => _pickDate(entryMode: DatePickerEntryMode.input),
                child: const Text('Type date'),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickTime,
                  icon: const Icon(Icons.schedule_outlined),
                  label: Text(widget.websiteRequest != null && !_timeChosen
                      ? tr('websiteRequestChooseTime')
                      : DateFormat('h:mm a').format(_startsAt)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: _employeeId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Planned mechanic (optional)',
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Unassigned'),
              ),
              ..._employees.map((employee) {
                final position =
                    employee['position_name']?.toString() ?? 'Employee';
                final style = employeeRoleStyle(position);
                return DropdownMenuItem<String?>(
                  value: employee['id']?.toString(),
                  child: Row(
                    children: [
                      Icon(style.icon, color: style.color, size: 19),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${EmployeeNicknameStore.displayName(employee)} — $position',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
            onChanged: (value) => setState(() => _employeeId = value),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: BriskersColors.appointments,
            ),
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_outlined),
            label: Text(
              _saving
                  ? 'Saving...'
                  : (_editing ? 'Update appointment' : 'Save appointment'),
            ),
          ),
        ],
      ),
    );
  }
}

class _BookingMessageDialog extends StatefulWidget {
  const _BookingMessageDialog({
    required this.bookedTime,
    required this.recipient,
    required this.draft,
    required this.subject,
  });

  final String bookedTime;
  final String recipient;
  final String draft;
  final String subject;

  @override
  State<_BookingMessageDialog> createState() => _BookingMessageDialogState();
}

class _BookingMessageDialogState extends State<_BookingMessageDialog> {
  late final _recipient = TextEditingController(text: widget.recipient);
  late final _draft = TextEditingController(text: widget.draft);
  String? _error;
  bool _opening = false;

  @override
  void dispose() {
    _recipient.dispose();
    _draft.dispose();
    super.dispose();
  }

  Future<void> _openEmail() async {
    final recipient = _recipient.text.trim();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(recipient) ||
        _draft.text.trim().isEmpty) {
      setState(() => _error = 'Enter a valid email address and a message.');
      return;
    }
    setState(() {
      _opening = true;
      _error = null;
    });
    final email = Uri(
      scheme: 'mailto',
      path: recipient,
      query: 'subject=${Uri.encodeComponent(widget.subject)}&body=${Uri.encodeComponent(_draft.text.trim())}',
    );
    try {
      if (!await launchUrl(email, mode: LaunchMode.externalApplication)) {
        throw StateError('No email app available');
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _opening = false;
          _error = 'Couldn’t open your email app. The appointment is booked.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    clipBehavior: Clip.antiAlias,
    titlePadding: EdgeInsets.zero,
    title: Container(
      decoration: const BoxDecoration(gradient: BriskersColors.blueHeader),
      padding: const EdgeInsets.all(20),
      child: const Text('Confirmation email',
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
    ),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${widget.bookedTime} Central Time'),
        const SizedBox(height: 16),
        TextField(controller: _recipient, keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'Customer email')),
        const SizedBox(height: 12),
        TextField(controller: _draft, minLines: 4, maxLines: 8,
          decoration: const InputDecoration(labelText: 'Confirmation message')),
        if (_error case final error?)
          Padding(padding: const EdgeInsets.only(top: 8),
            child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ],
    ),
    actions: [
      TextButton(onPressed: _opening ? null : () => Navigator.pop(context),
        child: const Text('Skip email')),
      FilledButton(onPressed: _opening ? null : _openEmail,
        child: const Text('Open email draft')),
    ],
  );
}
