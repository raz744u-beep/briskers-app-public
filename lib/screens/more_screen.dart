import 'package:flutter/material.dart';

import '../core/briskers_colors.dart';
import '../core/briskers_i18n.dart';
import '../core/supabase_config.dart';
import '../services/website_appointment_alerts.dart';
import 'expenses_screen.dart';
import 'settings/settings_screen.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({
    super.key,
    required this.businessId,
    required this.businessName,
    required this.roleCode,
    this.onBusinessNameChanged,
  });

  final String businessId;
  final String businessName;
  final String roleCode;
  final ValueChanged<String>? onBusinessNameChanged;

  @override
  Widget build(BuildContext context) {
    final owner = roleCode == 'owner';
    final canOpenExpenses = roleCode == 'owner' || roleCode == 'manager';
    final canOpenSettings = <String>{
      'owner',
      'manager',
      'office',
      'mechanic',
      'porter',
    }.contains(roleCode);

    return ListView(
      children: [
        if (canOpenExpenses)
          ListTile(
            leading: const Icon(
              Icons.receipt_long,
              color: BriskersColors.expenses,
            ),
            title: Text(tr('expensesIncome')),
            subtitle: Text(tr('expensesIncomeSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ExpensesScreen(
                    businessId: businessId,
                    roleCode: roleCode,
                  ),
                ),
              );
            },
          ),
        ListTile(
          leading: const Icon(Icons.calendar_month, color: BriskersColors.schedule),
          title: Text(tr('schedule')),
          subtitle: Text(tr('appointments')),
        ),
        if (owner)
          ListTile(
            leading: const Icon(Icons.analytics, color: BriskersColors.reports),
            title: Text(tr('reportsProfitability')),
            subtitle: Text(tr('reportsProfitabilitySub')),
          ),
        if (canOpenSettings) ...[
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings, color: BriskersColors.settings),
            title: Text(tr('settings')),
            subtitle: Text(tr('appOptions')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    businessId: businessId,
                    businessName: businessName,
                    roleCode: roleCode,
                    onBusinessNameChanged: onBusinessNameChanged,
                  ),
                ),
              );
            },
          ),
        ],
        const Divider(),
        ListTile(
          leading: const Icon(Icons.logout),
          title: Text(tr('signOut')),
          onTap: () async {
            final userId = supabase.auth.currentUser?.id;
            if (userId != null) {
              try {
                await WebsiteAppointmentAlerts(businessId, userId).disable();
              } catch (_) {
                // Sign-out must remain available when the phone loses internet.
              }
            }
            await supabase.auth.signOut();
          },
        ),
      ],
    );
  }
}
