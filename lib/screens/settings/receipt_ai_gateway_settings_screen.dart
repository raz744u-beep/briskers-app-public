import '../../services/receipt_scanning_notice.dart';
import 'package:flutter/material.dart';
import '../../services/receipt_ai_gateway_access.dart';

/// Owner-only enrollment of the receipt gateway credential.
/// This does not change the Briskers/Supabase connection mode and never
/// writes the token to SQLite, shared preferences, logs or the network.
class ReceiptAiGatewaySettingsScreen extends StatefulWidget {
  const ReceiptAiGatewaySettingsScreen({
    super.key,
    required this.businessId,
    required this.isOwner,
  });

  final String businessId;
  final bool isOwner;

  @override
  State<ReceiptAiGatewaySettingsScreen> createState() =>
      _ReceiptAiGatewaySettingsScreenState();
}

class _ReceiptAiGatewaySettingsScreenState
    extends State<ReceiptAiGatewaySettingsScreen> {
  final _access = ReceiptAiGatewayAccess();
  bool _showNotice = true;
  bool? _hasToken;
  bool _busy = true;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!widget.isOwner) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = 'Only the Owner may enroll this device.';
        });
      }
      return;
    }
    try {
      final notice = await ReceiptScanningNotice.shown(widget.businessId);
      final existing = await _access.read(widget.businessId);
      if (!mounted) return;
      setState(() {
        _showNotice = notice;
        _hasToken = existing != null && existing.isNotEmpty;
        _busy = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = 'Secure storage could not be opened on this device.';
        });
      }
    }
  }

  Future<void> _revoke() async {
    if (!widget.isOwner || _busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await _access.disconnect(widget.businessId);
      if (!mounted) return;
      setState(() {
        _hasToken = false;
        _message = 'This device no longer has a receipt AI token.';
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = 'Could not remove the token from secure storage.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Receipt AI connection')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'This connection sends only receipts you explicitly approve '
            'for online recognition. Briskers remains in its existing '
            'Force Offline/Auto mode for financial synchronization.',
          ),
          const SizedBox(height: 16),
          if (_hasToken case final saved?)
            Text(
              saved
                  ? 'Token saved on this device.'
                  : 'Connect receipt AI from Expenses to save a token on this device.',
            ),
          const SizedBox(height: 16),
          if (widget.isOwner) ...[
            SwitchListTile(
              title: const Text('Show scanning notice'),
              value: _showNotice,
              onChanged: _busy
                  ? null
                  : (value) async {
                      if (await ReceiptScanningNotice.setShown(
                            widget.businessId,
                            value,
                          ) &&
                          mounted) {
                        setState(() => _showNotice = value);
                      }
                    },
            ),
            if (_hasToken == true) ...[
              const InputDecorator(
                decoration: InputDecoration(
                  enabled: false,
                  labelText: 'Receipt gateway token',
                  border: OutlineInputBorder(),
                ),
                child: Text('••••••••'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy ? null : _revoke,
                icon: const Icon(Icons.phonelink_erase_outlined),
                label: const Text('Disconnect this device'),
              ),
            ],
          ],
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(_message!),
          ],
        ],
      ),
    );
  }
}
