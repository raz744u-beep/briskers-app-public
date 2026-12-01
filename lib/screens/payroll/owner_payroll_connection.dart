import 'dart:io';
import 'package:flutter/material.dart';
import '../../local/local_database_provider.dart';
import '../../services/device_owner_authorization.dart';
import '../../services/local_owner_authorization.dart';
import '../../services/payroll_owner_lan.dart';
import '../../services/payroll_owner_lease.dart';
import 'payroll_lan_controls.dart';

class OwnerPayrollConnections {
  static final Map<String, PayrollOwnerLan> _instances = {};
  static Future<PayrollOwnerLan> open(BuildContext context, String business,
      LocalOwnerGrant grant) async {
    grant.assertValid(business, grant.actorId);
    Future<LocalOwnerGrant?> approve(String device) async {
        if (!context.mounted) return null;
        final approved = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
          title: const Text('Connect your other Owner device?'),
          content: const Text('Approve only while you are connecting your own Briskers Owner device on shop Wi-Fi. This shares private payroll records.'),
          actions: [TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Approve connection'))],
        ));
        if (approved != true || !context.mounted) return null;
        return DeviceOwnerAuthorization.instance.authority.authorizeLocal(business);
      }
    final existing = _instances[business];
    if (existing != null && existing.actor == grant.actorId) { existing.approve = approve; return existing; }
    if (existing != null) await existing.close();
    final lease = await PayrollOwnerLease.platform(business);
    try { await lease.migrate(grant); } on PayrollPending { /* Join the current shop ledger. */ }
    final instance = PayrollOwnerLan(lease: lease, database: localDatabase,
      actor: grant.actorId,
      assertAccount: () {
        if (DeviceOwnerAuthorization.instance.currentIdentity()?.actorId != grant.actorId) {
          throw StateError('Owner account changed.');
        }
      },
      approve: approve);
    try { await instance.listen(InternetAddress.anyIPv4); } on SocketException {
      // The current lease holder can continue offline without LAN permission.
    }
    _instances[business] = instance;
    return instance;
  }
}

Future<void> showOwnerPayrollConnection(BuildContext context, String business) async {
  try {
    final grant = await DeviceOwnerAuthorization.instance.authority.authorizeLocal(business);
    if (!context.mounted) return;
    final service = await OwnerPayrollConnections.open(context, business, grant);
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialog) => _OwnerPayrollConnectionDialog(
        business: business,
        service: service,
        addresses: [
          for (final interface in interfaces)
            for (final address in interface.addresses)
              if (!address.isLoopback) '${address.address}:${service.port}',
        ],
      ),
    );
  } catch (error) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
  }
}


class _OwnerPayrollConnectionDialog extends StatefulWidget {
  const _OwnerPayrollConnectionDialog({
    required this.business,
    required this.service,
    required this.addresses,
  });

  final String business;
  final PayrollOwnerLan service;
  final List<String> addresses;

  @override
  State<_OwnerPayrollConnectionDialog> createState() =>
      _OwnerPayrollConnectionDialogState();
}

class _OwnerPayrollConnectionDialogState
    extends State<_OwnerPayrollConnectionDialog> {
  bool _busy = false;
  String? _result;

  Future<void> _run(
    Future<void> Function(LocalOwnerGrant grant) action,
    String success,
  ) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final grant = await DeviceOwnerAuthorization.instance.authority
          .authorizeLocal(widget.business);
      if (!mounted) return;
      await action(grant);
      if (mounted) setState(() => _result = success);
    } catch (error) {
      if (mounted) setState(() => _result = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    final address = await payrollLanInput(
      context,
      'Connect to shop payroll',
      'Other Owner device Wi-Fi address',
    );
    if (address == null || !mounted) return;
    await _run(
      (grant) => widget.service.connect(address, grant),
      'Owner device connected.',
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Shop payroll Wi-Fi'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Open this screen on both Owner devices on shop Wi-Fi. '
            'On the receiving device, connect using the other device’s address, then sync history.',
          ),
          const SizedBox(height: 12),
          if (widget.addresses.isEmpty)
            const Text('No Wi-Fi address is available on this device.')
          else ...[
            const Text('This device’s Wi-Fi address'),
            for (final address in widget.addresses) SelectableText(address),
          ],
          if (_busy) const LinearProgressIndicator(),
          if (_result case final result?) Text(result),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      TextButton(
        onPressed: _busy ? null : _connect,
        child: const Text('Connect Owner device'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _run(
          widget.service.syncHistory,
          'Service tasks and payroll history synced on this device.',
        ),
        child: const Text('Sync history'),
      ),
    ],
  );
}
