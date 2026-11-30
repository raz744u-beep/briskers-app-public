import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/briskers_i18n.dart';
import '../../services/website_appointment_inbox.dart';

class WebsiteAppointmentInboxScreen extends StatefulWidget {
  const WebsiteAppointmentInboxScreen({super.key, required this.inbox});

  final WebsiteAppointmentInbox inbox;

  @override
  State<WebsiteAppointmentInboxScreen> createState() =>
      _WebsiteAppointmentInboxScreenState();
}

class _WebsiteAppointmentInboxScreenState
    extends State<WebsiteAppointmentInboxScreen> {
  List<WebsiteAppointmentRequest> _requests = [];
  bool _enabled = false;
  bool _busy = true;
  String? _errorKey;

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
      if (enable != null) await widget.inbox.setEnabled(enable);
      final enabled = await widget.inbox.isEnabled();
      final cached = await widget.inbox.cachedRequests();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _requests = cached;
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
