import 'reports/owner_reports_screen.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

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
    this.onSettingsTap,
    this.onReportsTap,
  });

  final String businessId;
  final String businessName;
  final String roleCode;
  final ValueChanged<String>? onBusinessNameChanged;
  final VoidCallback? onSettingsTap;
  final VoidCallback? onReportsTap;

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
        ListTile(
          title: Text(tr('more'), style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(color: BriskersPageAccent.of(context), fontWeight: FontWeight.w800)),
        ),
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
            trailing: const Icon(Icons.chevron_right),
            onTap: onReportsTap ?? () => Navigator.push<void>(context, MaterialPageRoute(
              builder: (_) => OwnerReportsScreen(businessId: businessId, isOwner: true))),
          ),
        if (canOpenSettings) ...[
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings, color: BriskersColors.settings),
            title: Text(tr('settings')),
            subtitle: Text(tr('appOptions')),
            trailing: const Icon(Icons.chevron_right),
            onTap: onSettingsTap ?? () {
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
          leading: const Icon(Icons.info_outline, color: BriskersColors.settings),
          title: const Text('About Briskers'),
          subtitle: FutureBuilder<PackageInfo>(
            future: PackageInfo.fromPlatform(),
            builder: (context, snapshot) {
              final info = snapshot.data;
              return Text(info == null ? 'App version and build number' : 'Version ${info.version} • Build ${info.buildNumber}');
            },
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final info = await PackageInfo.fromPlatform();
            if (!context.mounted) return;
            showAboutDialog(context: context, applicationName: 'Briskers', applicationVersion: 'Version ${info.version} (Build ${info.buildNumber})');
          },
        ),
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
