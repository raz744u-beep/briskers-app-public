import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_i18n.dart';
import '../../services/appointment_sync_service.dart';
import '../../services/website_appointment_alerts.dart';
import '../../services/website_appointment_inbox.dart';
import '../../services/offline_document_draft_service.dart';
import '../../services/website_request_save.dart';
import 'appointment_manage_screen.dart';
import 'website_request_customer_dialog.dart';

class WebsiteAppointmentInboxScreen extends StatefulWidget {
  const WebsiteAppointmentInboxScreen({
    super.key,
    required this.inbox,
    required this.onBooked,
  });

  final WebsiteAppointmentInbox inbox;
  final Future<void> Function() onBooked;

  @override
  State<WebsiteAppointmentInboxScreen> createState() =>
      _WebsiteAppointmentInboxScreenState();
}

class _WebsiteAppointmentInboxScreenState
    extends State<WebsiteAppointmentInboxScreen> {
  List<WebsiteAppointmentRequest> _requests = [];
  final _appointmentSync = AppointmentSyncService();
  Set<String> _booked = {};
  bool _enabled = false;
  bool _alertsAvailable = false;
  bool _alertsEnabled = false;
  bool _busy = true;
  String? _errorKey;

  late final _alerts = WebsiteAppointmentAlerts(
    widget.inbox.businessId,
    widget.inbox.userId,
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool? enable}) async {
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      if (enable == false) await _alerts.disable();
      if (enable != null) await widget.inbox.setEnabled(enable);
      final enabled = await widget.inbox.isEnabled();
      final alertsAvailable =
          enabled && await WebsiteAppointmentAlerts.available();
      final alertsEnabled = alertsAvailable && await _alerts.isEnabled();
      final cached = await widget.inbox.cachedRequests();
      final booked = enabled
          ? await _appointmentSync.websiteBookings(widget.inbox.businessId)
          : <String>{};
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _alertsAvailable = alertsAvailable;
        _alertsEnabled = alertsEnabled;
        _requests = cached;
        _booked = booked;
      });
      if (enabled) {
        final requests = await widget.inbox.refresh();
        if (mounted) setState(() => _requests = requests);
      }
    } catch (_) {
      if (mounted) setState(() => _errorKey = 'websiteRequestsUnavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setAlerts(bool enabled) async {
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      if (enabled && !await _alerts.enable()) {
        if (mounted) setState(() => _errorKey = 'websiteAlertsUnavailable');
        return;
      }
      if (!enabled) await _alerts.disable();
      if (mounted) setState(() => _alertsEnabled = enabled);
    } catch (_) {
      if (mounted) setState(() => _errorKey = 'websiteAlertsUnavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _book(WebsiteAppointmentRequest request) async {
    final operationId = request.bookingOperationId;
    if (operationId == null || _booked.contains(operationId)) return;
    if (request.isEstimate) {
      try {
        final saved = await confirmWebsiteRequestCustomer(context,
          WebsiteRequestSave(widget.inbox.businessId, request),
          action: 'Save draft estimate',
          write: (customer, name, vehicle, label) async {
            await _appointmentSync.recordWebsiteBooking(widget.inbox.businessId, operationId);
            await OfflineDocumentDraftService().createStandaloneEstimate(
              widget.inbox.businessId, customerId: customer, customerName: name,
              vehicleId: vehicle, vehicleLabel: label, initialMemo: request.serviceNeeded,
            );
          },
        );
        if (mounted && saved) setState(() => _booked.add(operationId));
      } catch (_) {
        if (mounted) setState(() => _errorKey = 'websiteRequestsUnavailable');
      }
      return;
    }
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AppointmentManageScreen(
          businessId: widget.inbox.businessId,
          websiteRequest: request,
        ),
      ),
    );
    if (mounted && saved == true) {
      setState(() => _booked.add(operationId));
      await widget.onBooked();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('websiteRequests')),
        actions: [
          if (_enabled)
            IconButton(
              tooltip: MaterialLocalizations.of(context)
                  .refreshIndicatorSemanticLabel,
              onPressed: _busy ? null : () => _load(),
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: ListView(
        children: [
          SwitchListTile(
            title: Text(tr('receiveWebsiteRequests')),
            subtitle: Text(tr('receiveWebsiteRequestsDescription')),
            value: _enabled,
            onChanged: _busy ? null : (enabled) => _load(enable: enabled),
          ),
          if (_alertsAvailable)
            SwitchListTile(
              title: Text(tr('websiteAppointmentAlerts')),
              value: _alertsEnabled,
              onChanged: _busy ? null : _setAlerts,
            )
          else if (_enabled && !_busy && WebsiteAppointmentAlerts.supportedPlatform)
            ListTile(
              title: Text(tr('websiteAlertsInitializationFailed')),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_errorKey case final key?) ListTile(title: Text(tr(key))),
          if (_enabled && !_busy && _requests.isEmpty && _errorKey == null)
            ListTile(title: Text(tr('noWebsiteRequests'))),
          for (final request in _requests)
            ExpansionTile(
              key: ValueKey(request.id),
              title: Text(
                request.name.isEmpty ? tr('websiteRequest') : request.name,
              ),
              subtitle: Text(
                [
                  request.vehicle,
                  DateFormat.yMMMd(BriskersLanguageController.instance.code)
                      .add_jm()
                      .format(request.receivedAt.toLocal()),
                ].where((value) => value.isNotEmpty).join(' · '),
              ),
              children: [
                if (request.needsReview)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(tr('websiteRequestNeedsReview')),
                  ),
                if (_booked.contains(request.bookingOperationId))
                  ListTile(title: Text(request.isEstimate ? 'Draft estimate saved' : tr('websiteRequestBooked')))
                else if (request.bookingOperationId != null)
                  ListTile(
                    leading: const Icon(Icons.event_available_outlined),
                    title: Text(request.isEstimate ? 'Save draft estimate' : tr('bookWebsiteRequest')),
                    onTap: () => _book(request),
                  ),
                for (final (label, value) in [
                  ('websiteRequestPhone', request.phone),
                  ('websiteRequestEmail', request.email),
                  ('websiteRequestPreferredTime', request.preference),
                  ('websiteRequestService', request.serviceNeeded),
                ])
                  if (value.isNotEmpty)
                    ListTile(
                      title: Text(tr(label)),
                      subtitle: SelectableText(value),
                    ),
              ],
            ),
        ],
      ),
    );
  }
}
