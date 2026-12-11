import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../core/briskers_i18n.dart';
import '../../services/appointment_sync_service.dart';
import '../../services/website_appointment_alerts.dart';
import '../../services/website_appointment_inbox.dart';
import '../../services/offline_document_draft_service.dart';
import '../../services/website_request_save.dart';
import '../jobs/job_document_screen.dart';
import '../payroll/approved_tasks_ui.dart';
import 'appointment_manage_screen.dart';
import 'website_request_customer_dialog.dart';

class WebsiteAppointmentInboxScreen extends StatefulWidget {
  const WebsiteAppointmentInboxScreen({
    super.key,
    required this.inbox,
    required this.onBooked,
    required this.roleCode,
    this.sharedBottomNavigationBar,
    this.requestId,
    this.onRemoved,
    this.onViewSchedule,
  });

  static int _openCount = 0;
  static bool get isOpen => _openCount > 0;

  final WebsiteAppointmentInbox inbox;
  final String? requestId;
  final String roleCode;
  final Widget? sharedBottomNavigationBar;
  final Future<void> Function() onBooked;
  final VoidCallback? onRemoved;
  final ValueChanged<DateTime>? onViewSchedule;

  @override
  State<WebsiteAppointmentInboxScreen> createState() =>
      _WebsiteAppointmentInboxScreenState();
}

class _WebsiteAppointmentInboxScreenState
    extends State<WebsiteAppointmentInboxScreen> {
  List<WebsiteAppointmentRequest> _requests = [];
  late final StreamSubscription<List<WebsiteAppointmentRequest>> _updates;
  final _appointmentSync = AppointmentSyncService();
  Set<String> _booked = {};
  bool _enabled = false;
  bool _alertsAvailable = false;
  bool _checkingAlerts = false;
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
    WebsiteAppointmentInboxScreen._openCount++;
    _updates = widget.inbox.updates.listen((requests) {
      if (!mounted || !_enabled) return;
      setState(() {
        _requests = requests;
        if (_errorKey == 'websiteRequestsUnavailable') _errorKey = null;
      });
    });
    _load();
  }

  @override
  void dispose() {
    WebsiteAppointmentInboxScreen._openCount--;
    unawaited(_updates.cancel());
    super.dispose();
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
      final cached = await widget.inbox.cachedRequests();
      final booked = enabled
          ? await _appointmentSync.websiteBookings(widget.inbox.businessId)
              .timeout(const Duration(seconds: 5))
          : <String>{};
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        if (!enabled) {
          _alertsAvailable = false;
          _alertsEnabled = false;
        }
        _requests = cached;
        _booked = booked;
      });
      if (enabled) {
        unawaited(_loadAlertStatus());
        final requests = await widget.inbox.refresh()
            .timeout(const Duration(seconds: 18));
        if (mounted) setState(() => _requests = requests);
      }
    } catch (_) {
      if (mounted) setState(() => _errorKey = 'websiteRequestsUnavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadAlertStatus() async {
    if (_checkingAlerts) return;
    setState(() => _checkingAlerts = true);
    var available = false;
    var enabled = false;
    try {
      available = await WebsiteAppointmentAlerts.available();
      enabled = available && await _alerts.isEnabled();
    } catch (_) {
      available = false;
    }
    if (!mounted) return;
    setState(() {
      _checkingAlerts = false;
      _alertsAvailable = _enabled && available;
      _alertsEnabled = _enabled && enabled;
    });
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
      String? savedEstimateId;
      try {
        final saved = await confirmWebsiteRequestCustomer(context,
          WebsiteRequestSave(widget.inbox.businessId, request),
          action: 'Save draft estimate',
          write: (customer, name, vehicle, label) async {
            final estimateId = await OfflineDocumentDraftService().createStandaloneEstimate(
              widget.inbox.businessId, customerId: customer, customerName: name,
              vehicleId: vehicle, vehicleLabel: label, initialMemo: request.serviceNeeded,
            );
            await _appointmentSync.recordWebsiteEstimate(
              widget.inbox.businessId, operationId, estimateId,
            );
            savedEstimateId = estimateId;
          },
        );
        if (!mounted || !saved || savedEstimateId == null) return;
        setState(() => _booked.add(operationId));
        unawaited(widget.onBooked().catchError((Object _) {}));
        await _showEstimateSaved(savedEstimateId!);
      } catch (_) {
        if (mounted) setState(() => _errorKey = 'websiteRequestsUnavailable');
      }
      return;
    }
    DateTime? bookedDay;
    final showSchedule = widget.onViewSchedule;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AppointmentManageScreen(
          businessId: widget.inbox.businessId,
          websiteRequest: request,
          onViewSchedule: showSchedule == null ? null : (day) => bookedDay = day,
        ),
      ),
    );
    if (mounted && saved == true) {
      setState(() => _booked.add(operationId));
      final refresh = widget.onBooked;
      if (bookedDay case final day?) {
        Navigator.pop(context);
        showSchedule?.call(day);
      }
      await refresh();
    }
  }

  Future<void> _showEstimateSaved(String estimateId) async {
    final view = await showModuleDialog<bool>(
      context: context,
      accent: BriskersColors.estimateAction,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Estimate saved'),
        content: const Text('You can open the draft now and start working on it.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Dismiss'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('View Estimate'),
          ),
        ],
      ),
    );
    if (!mounted || view != true) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => JobDocumentScreen(
        businessId: widget.inbox.businessId,
        documentId: estimateId,
        roleCode: widget.roleCode,
        isOwner: widget.roleCode == 'owner',
        freshlyCreated: true,
        sharedBottomNavigationBar: widget.sharedBottomNavigationBar,
      ),
    ));
  }

  Future<void> _remove(WebsiteAppointmentRequest request) async {
    final confirmed = await showModuleDialog<bool>(
      context: context,
      accent: BriskersColors.appointments,
      builder: (context) => AlertDialog(
        title: const Text('Remove website request?'),
        content: const Text('This removes the request from this device’s inbox.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: BriskersColors.destructive),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove request'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.inbox.removeRequest(request.id);
      if (mounted) {
        setState(() => _requests = _requests.where((row) => row.id != request.id).toList());
        widget.onRemoved?.call();
      }
    } catch (_) {
      if (mounted) setState(() => _errorKey = 'websiteRequestRemoveFailed');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pendingRequests = _requests.where(
      (request) => !_booked.contains(request.bookingOperationId),
    );
    // A notification highlights one request while leaving the inbox browsable.
    final focused = pendingRequests
        .where((request) => request.id == widget.requestId)
        .firstOrNull;
    final visibleRequests = [
      ?focused,
      ...pendingRequests.where((request) => request.id != focused?.id),
    ];
    return Theme(
      data: theme.copyWith(
        colorScheme: colors.copyWith(
          primary: BriskersColors.appointments,
          onPrimary: Colors.white,
        ),
      ),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: taskCanvas,
          appBar: ApprovedTasksHeader(
            title: tr('websiteRequests'),
            titleFontSize: 17,
            titleMaxLines: 2,
            actions: [
              if (_enabled)
                IconButton(
                  color: Colors.white,
                  tooltip: MaterialLocalizations.of(context)
                      .refreshIndicatorSemanticLabel,
                  onPressed: _busy ? null : () => _load(),
                  icon: const Icon(Icons.refresh),
                ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              children: [
                Material(
                  color: BriskersColors.appointments.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: SwitchListTile(
                    title: Text(tr('receiveWebsiteRequests')),
                    subtitle: Text(tr('receiveWebsiteRequestsDescription')),
                    value: _enabled,
                    onChanged: _busy
                        ? null
                        : (enabled) => _load(enable: enabled),
                  ),
                ),
                if (_alertsAvailable)
                  SwitchListTile(
                    title: Text(tr('websiteAppointmentAlerts')),
                    value: _alertsEnabled,
                    onChanged: _busy ? null : _setAlerts,
                  )
                else if (_enabled &&
                    !_busy &&
                    !_checkingAlerts &&
                    WebsiteAppointmentAlerts.supportedPlatform)
                  ListTile(
                    leading: Icon(
                      Icons.notifications_off_outlined,
                      color: colors.error,
                    ),
                    title: Text(tr('websiteAlertsStartupFailed')),
                    subtitle: Text(
                      WebsiteAppointmentAlerts.startupFailureCode ??
                          tr('websiteAlertsUnavailable'),
                    ),
                    trailing: TextButton(
                      onPressed: _loadAlertStatus,
                      child: Text(tr('websiteAlertsRetry')),
                    ),
                  ),
                if (_busy) const LinearProgressIndicator(),
                if (_errorKey case final key?) ListTile(title: Text(tr(key))),
                if (_enabled &&
                    !_busy &&
                    visibleRequests.isEmpty &&
                    _errorKey == null)
                  ListTile(title: Text(tr('noWebsiteRequests'))),
                if (visibleRequests.isNotEmpty) const SizedBox(height: 10),
                for (final request in visibleRequests)
                  _requestCard(context, request),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _requestCard(BuildContext context, WebsiteAppointmentRequest request) {
    final colors = Theme.of(context).colorScheme;
    final operationId = request.bookingOperationId;
    final accent = request.isEstimate
        ? BriskersColors.estimates
        : BriskersColors.appointments;
    final icon = request.isEstimate
        ? Icons.description_outlined
        : Icons.event_available_outlined;
    return ApprovedTaskCardSurface(
      key: ValueKey(request.id),
      borderColor: accent,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExpansionTile(
              initiallyExpanded: widget.requestId == request.id,
              shape: const Border(),
              collapsedShape: const Border(),
              iconColor: accent,
              collapsedIconColor: accent,
              tilePadding: const EdgeInsets.symmetric(horizontal: 14),
              childrenPadding: const EdgeInsets.fromLTRB(14, 2, 14, 4),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              leading: Icon(icon, color: accent),
              title: Text(
                request.name.isEmpty ? tr('websiteRequest') : request.name,
                style: const TextStyle(
                  color: taskNavy,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text(
                [
                  request.vehicle,
                  DateFormat.yMMMd(BriskersLanguageController.instance.code)
                      .add_jm()
                      .format(request.receivedAt.toLocal()),
                ].where((value) => value.isNotEmpty).join(' · '),
                style: const TextStyle(color: BriskersColors.secondaryText),
              ),
              children: [
                if (request.needsReview)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      tr('websiteRequestNeedsReview'),
                      style: const TextStyle(color: taskAmber),
                    ),
                  ),
                for (final (label, value) in [
                  ('websiteRequestPhone', request.phone),
                  ('websiteRequestEmail', request.email),
                  ('websiteRequestPreferredTime', request.preference),
                  ('websiteRequestService', request.serviceNeeded),
                ])
                  if (value.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr(label),
                            style: const TextStyle(
                              color: BriskersColors.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SelectableText(
                            value,
                            style: const TextStyle(
                              color: BriskersColors.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: BriskersColors.destructive,
                  ),
                  onPressed: _busy ? null : () => _remove(request),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove request'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
              child: operationId == null
                  ? Text(
                      tr('websiteRequestActionUnavailable'),
                      style: TextStyle(color: colors.error),
                    )
                  : FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(44),
                      ),
                      onPressed: _busy ? null : () => _book(request),
                      icon: Icon(icon),
                      label: Text(
                        request.isEstimate
                            ? 'Save draft estimate'
                            : tr('bookWebsiteRequest'),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
