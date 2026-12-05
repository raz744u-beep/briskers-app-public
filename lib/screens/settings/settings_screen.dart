import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../core/briskers_i18n.dart';
import '../../core/connection_mode.dart';
import '../../widgets/briskers_page_header.dart';
import '../../services/appointment_workflow_preferences.dart';
import '../../services/customer_workflow_preferences.dart';
import '../kiosk/kiosk_checkin_screen.dart';
import 'catalog_settings_screen.dart';
import 'backup_settings_screen.dart';
import 'email_templates_settings_screen.dart';
import 'diagnostics_screen.dart';
import 'document_numbering_settings_screen.dart';
import 'employees_settings_screen.dart';
import 'expense_settings_screen.dart';
import 'friday_closeout_setting.dart';
import 'job_statuses_settings_screen.dart';
import 'kiosk_checkin_settings_screen.dart';
import 'invoice_closing_setting.dart';
import 'invoice_statuses_settings_screen.dart';
import 'language_settings_screen.dart';
import 'navigation_settings_screen.dart';
import 'local_sync_status_screen.dart';
import 'item_categories_settings_screen.dart';
import 'payment_methods_settings_screen.dart';
import 'receipt_training_samples_screen.dart';
import 'receipt_ai_gateway_settings_screen.dart';
import 'shop_info_settings_screen.dart';
import 'tax_invoicing_settings_screen.dart';
import 'warranty_payment_calculator_screen.dart';
import 'warranty_workflow_settings_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.businessId,
    required this.businessName,
    required this.roleCode,
    this.onBusinessNameChanged,
    this.sharedBottomNavigationBar,
  });

  final String businessId;
  final String businessName;
  final String roleCode;
  final ValueChanged<String>? onBusinessNameChanged;
  final Widget? sharedBottomNavigationBar;

  Future<void> _chooseConnectionMode(BuildContext context) async {
    final controller = BriskersConnectionModeController.instance;
    final selected = await showModalBottomSheet<BriskersConnectionMode>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Connection Mode',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              subtitle: Text(
                'Temporary testing control. Auto is the normal production mode.',
              ),
            ),
            for (final mode in BriskersConnectionMode.values)
              ListTile(
                leading: Icon(
                  controller.mode == mode
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: BriskersColors.settings,
                ),
                title: Text(
                  switch (mode) {
                    BriskersConnectionMode.auto => 'Auto',
                    BriskersConnectionMode.online => 'Force Online',
                    BriskersConnectionMode.offline => 'Force Offline',
                  },
                ),
                subtitle: Text(
                  switch (mode) {
                    BriskersConnectionMode.auto =>
                      'Use local data first and sync online when available.',
                    BriskersConnectionMode.online =>
                      'Require server calls so online/API problems are visible.',
                    BriskersConnectionMode.offline =>
                      'Block Briskers server calls and test only local/offline behavior.',
                  },
                ),
                onTap: () => Navigator.pop(sheetContext, mode),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (selected == null) return;
    await controller.setMode(selected);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Connection mode: ${controller.label}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: sharedBottomNavigationBar,
      appBar: AppBar(
        toolbarHeight: 68,
        title: BriskersPageTitle(title: tr('settings'), logoHeight: 40,
            color: BriskersPageAccent.of(context)),
      ),
      body: _SettingsSearchList(
        entries: [
          if (roleCode == 'owner' && Theme.of(context).platform == TargetPlatform.android)
            ListTile(
              leading: const Icon(Icons.backup_outlined, color: BriskersColors.settings),
              title: const Text('Backup & Restore'),
              subtitle: const Text('Save and verify a complete offline copy'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push<void>(context, MaterialPageRoute(
                builder: (_) => BackupSettingsScreen(businessId: businessId),
              )),
            ),
          if (roleCode == 'owner')
            _SettingsSearchEntry(
              keywords: 'Offer the next action for new customers job invoice estimate',
              child: _CustomerNextActionSetting(businessId: businessId),
            ),
          if (roleCode == 'owner')
            _SettingsSearchEntry(
              keywords: 'Friday Closeout on Home dashboard show starting at time',
              child: FridayCloseoutSetting(key: ValueKey(businessId), businessId: businessId),
            ),
          if (roleCode == 'owner')
            ListTile(
              leading: const Icon(Icons.view_week_outlined, color: BriskersColors.settings),
              title: const Text('Navigation'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push<void>(context, MaterialPageRoute(
                builder: (_) => NavigationSettingsScreen(
                  businessId: businessId,
                  sharedBottomNavigationBar: sharedBottomNavigationBar,
                ),
              )),
            ),
          ListTile(
            leading: const Icon(Icons.translate, color: BriskersColors.settings),
            title: Text(tr('language')),
            subtitle: Text(tr('languageSubtitle')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const LanguageSettingsScreen(),
                ),
              );
            },
          ),
          if (roleCode == 'owner')
            ListTile(
              leading: const Icon(
                Icons.numbers,
                color: BriskersColors.settings,
              ),
              title: const Text('Document Numbering'),
              subtitle: const Text('Next invoice, estimate and job numbers'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => DocumentNumberingSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              ),
            ),
          ListTile(
            leading: const Icon(
              Icons.storage_outlined,
              color: BriskersColors.settings,
            ),
            title: Text(tr('localDatabaseSync')),
            subtitle: Text(tr('localDatabaseSyncSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => LocalSyncStatusScreen(
                    businessId: businessId,
                    isOwner: roleCode == 'owner',
                  ),
                ),
              );
            },
          ),
          if (roleCode == 'owner' || roleCode == 'office')
            _SettingsSearchEntry(
              keywords: 'Connection Mode sync auto force online offline',
              child: AnimatedBuilder(
              animation: BriskersConnectionModeController.instance,
              builder: (context, _) {
                final controller =
                    BriskersConnectionModeController.instance;
                final icon = switch (controller.mode) {
                  BriskersConnectionMode.auto => Icons.sync_alt,
                  BriskersConnectionMode.online => Icons.cloud_done_outlined,
                  BriskersConnectionMode.offline => Icons.cloud_off_outlined,
                };
                return ListTile(
                  leading: Icon(icon, color: BriskersColors.settings),
                  title: const Text('Connection Mode'),
                  subtitle: Text(
                    '${controller.label} • temporary testing control',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _chooseConnectionMode(context),
                );
              },
              ),
            ),
          if (roleCode == 'owner')
            ListTile(
              leading: const Icon(
                Icons.health_and_safety_outlined,
                color: BriskersColors.settings,
              ),
              title: const Text('Diagnostics'),
              subtitle: const Text(
                'Owner/developer health checks for offline data, sync and integrity',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => DiagnosticsScreen(
                      businessId: businessId,
                      roleCode: roleCode,
                    ),
                  ),
                );
              },
            ),
          ListTile(
            leading: const Icon(
              Icons.calculate_outlined,
              color: BriskersColors.invoices,
            ),
            title: Text(tr('warrantyPaymentCalculator')),
            subtitle: Text(tr('warrantyPaymentCalculatorSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const WarrantyPaymentCalculatorScreen(),
                ),
              );
            },
          ),
          if (const {'owner', 'manager', 'office'}.contains(roleCode))
            _SettingsSearchEntry(
              keywords: 'Open Schedule after booking appointment calendar date',
              child: _OpenScheduleAfterBookingSetting(
                key: ValueKey(businessId), businessId: businessId,
              ),
            ),
          if (roleCode == 'owner') ...[
            const Divider(),
            ListTile(
              leading: const Icon(
                Icons.shield_outlined,
                color: BriskersColors.invoices,
              ),
              title: const Text('Warranty & invoice notes'),
              subtitle: const Text(
                'Warranty companies, standard notes and disclaimer templates',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => WarrantyWorkflowSettingsScreen(
                      businessId: businessId,
                      sharedBottomNavigationBar: sharedBottomNavigationBar,
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.storefront,
                color: BriskersColors.settings,
              ),
            title: Text(tr('shopInformation')),
            subtitle: Text(tr('shopInformationSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ShopInfoSettingsScreen(
                    businessId: businessId,
                    fallbackBusinessName: businessName,
                    onBusinessNameChanged: onBusinessNameChanged,
                  ),
                ),
              );
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(
              Icons.touch_app_outlined,
              color: BriskersColors.schedule,
            ),
            title: Text(tr('kioskCheckIn')),
            subtitle: Text(tr('kioskCheckInSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => KioskCheckInSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
              leading: const Icon(
                Icons.play_circle_outline,
                color: BriskersColors.schedule,
              ),
              title: Text(tr('startKioskMode')),
              subtitle: Text(tr('startKioskModeSub')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => KioskCheckInScreen(
                      businessId: businessId,
                      businessName: businessName,
                      allowExit: true,
                    ),
                  ),
                );
              },
            ),
          const Divider(),
          ListTile(
            leading: const Icon(
              Icons.people_alt_outlined,
              color: BriskersColors.customers,
            ),
            title: Text(tr('employees')),
            subtitle: Text(tr('employeesSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => EmployeesSettingsScreen(
                    sharedBottomNavigationBar: sharedBottomNavigationBar,
                    businessId: businessId,
                    isOwner: roleCode == 'owner',
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.rule_folder_outlined,
              color: BriskersColors.jobs,
            ),
            title: Text(tr('jobStatuses')),
            subtitle: Text(tr('jobStatusesSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => JobStatusesSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.receipt_long_outlined,
              color: BriskersColors.invoices,
            ),
            title: Text(tr('invoiceStatuses')),
            subtitle: Text(tr('invoiceStatusesSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => InvoiceStatusesSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          if (roleCode == 'owner')
            _SettingsSearchEntry(
              keywords: 'Finalize payments separately close invoice closing',
              child: InvoiceClosingSetting(
                key: ValueKey(businessId),
                businessId: businessId,
              ),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(
              Icons.inventory_2_outlined,
              color: BriskersColors.invoices,
            ),
            title: Text(tr('itemsCatalog')),
            subtitle: Text(tr('itemsCatalogSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CatalogSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.category_outlined,
              color: BriskersColors.invoices,
            ),
            title: Text(tr('itemCategories')),
            subtitle: Text(tr('itemCategoriesSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ItemCategoriesSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.receipt_long_outlined,
              color: BriskersColors.jobs,
            ),
            title: Text(tr('taxesInvoicing')),
            subtitle: Text(tr('taxesInvoicingSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TaxInvoicingSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.email_outlined,
              color: BriskersColors.invoices,
            ),
            title: const Text('Email templates'),
            subtitle: const Text('Edit Gmail subject and message body'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => EmailTemplatesSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          if (roleCode == 'owner')
            ListTile(
              leading: const Icon(
                Icons.lock_outline,
                color: BriskersColors.expenses,
              ),
              title: const Text('Receipt AI connection'),
              subtitle: const Text(
                'Set up the secure online receipt reader on this device.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ReceiptAiGatewaySettingsScreen(
                      businessId: businessId,
                      isOwner: roleCode == 'owner',
                    ),
                  ),
                );
              },
            ),
          ListTile(
            leading: const Icon(
              Icons.psychology_outlined,
              color: BriskersColors.expenses,
            ),
            title: Text(tr('aiReceiptSamples')),
            subtitle: Text(tr('aiReceiptSamplesSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ReceiptTrainingSamplesScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.account_balance_wallet_outlined,
              color: BriskersColors.expenses,
            ),
            title: Text(tr('transactionsSetup')),
            subtitle: Text(tr('transactionsSetupSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ExpenseSettingsScreen(
                    businessId: businessId,
                    canDeletePayees: roleCode == 'owner',
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(
              Icons.payments_outlined,
              color: BriskersColors.expenses,
            ),
            title: Text(tr('paymentMethods')),
            subtitle: Text(tr('paymentMethodsSub')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PaymentMethodsSettingsScreen(
                    businessId: businessId,
                  ),
                ),
              );
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(
              Icons.notifications_outlined,
              color: BriskersColors.schedule,
            ),
            title: Text(tr('notifications')),
            subtitle: Text(tr('notificationsSub')),
          ),
          ],
        ],
      ),
    );
  }
}

class _SettingsSearchEntry extends StatelessWidget {
  const _SettingsSearchEntry({required this.keywords, required this.child});

  final String keywords;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

class _SettingsSearchList extends StatefulWidget {
  const _SettingsSearchList({required this.entries});

  final List<Widget> entries;

  @override
  State<_SettingsSearchList> createState() => _SettingsSearchListState();
}

class _SettingsSearchListState extends State<_SettingsSearchList> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _text(Widget? widget) => widget is Text
      ? widget.data ?? widget.textSpan?.toPlainText() ?? ''
      : '';

  String _terms(Widget entry) => switch (entry) {
    _SettingsSearchEntry(:final keywords) => keywords,
    ListTile(:final title, :final subtitle) => [
      _text(title), _text(subtitle),
      if (_text(title) == 'Navigation') 'tabs page colors colour reorder',
      if (_text(title) == 'Receipt AI connection') 'token gateway scan',
      if (_text(title) == tr('transactionsSetup')) 'payees vendor credit card fee accounts categories recurring quick transactions',
    ].join(' '),
    _ => '',
  };

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final words = query.split(RegExp(r'\s+'));
    final entries = query.isEmpty ? widget.entries : widget.entries.where((entry) {
      final terms = _terms(entry).toLowerCase();
      return words.every(terms.contains);
    }).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: SearchBar(
            controller: _search,
            hintText: tr('searchSettings'),
            leading: const Icon(Icons.search),
            onChanged: (_) => setState(() {}),
            onTapOutside: (_) => FocusScope.of(context).unfocus(),
            trailing: [
              if (_search.text.isNotEmpty)
                IconButton(
                  tooltip: tr('clearSettingsSearch'),
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(_search.clear),
                ),
            ],
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(child: Text(tr('noMatchingSettings')))
              : ListView(
                  key: ValueKey(query.isEmpty),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  children: entries,
                ),
        ),
      ],
    );
  }
}

class _OpenScheduleAfterBookingSetting extends StatefulWidget {
  const _OpenScheduleAfterBookingSetting({super.key, required this.businessId});

  final String businessId;

  @override
  State<_OpenScheduleAfterBookingSetting> createState() =>
      _OpenScheduleAfterBookingSettingState();
}

class _OpenScheduleAfterBookingSettingState
    extends State<_OpenScheduleAfterBookingSetting> {
  late final _preferences = AppointmentWorkflowPreferences(widget.businessId);
  bool? _enabled;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _preferences.openScheduleAfterBooking().catchError((Object _) => false)
        .then((value) {
          if (mounted) setState(() => _enabled = value);
        });
  }

  Future<void> _save(bool enabled) async {
    setState(() => _saving = true);
    try {
      if (!await _preferences.setOpenScheduleAfterBooking(enabled)) {
        throw StateError('Preference could not be saved.');
      }
      if (mounted) setState(() => _enabled = enabled);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the appointment setting.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    secondary: const Icon(Icons.calendar_month_outlined, color: BriskersColors.appointments),
    title: const Text('Open Schedule after booking'),
    subtitle: const Text('Show the booked date after you dismiss the confirmation.'),
    value: _enabled ?? false,
    onChanged: _enabled == null || _saving ? null : _save,
  );
}

class _CustomerNextActionSetting extends StatefulWidget {
  const _CustomerNextActionSetting({required this.businessId});
  final String businessId;

  @override
  State<_CustomerNextActionSetting> createState() => _CustomerNextActionSettingState();
}

class _CustomerNextActionSettingState extends State<_CustomerNextActionSetting> {
  late final _prefs = CustomerWorkflowPreferences(widget.businessId);
  bool? _enabled;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _prefs.offerNextAction().then((value) {
      if (mounted) setState(() => _enabled = value);
    }, onError: (Object _) {
      if (mounted) setState(() => _enabled = true);
    });
  }

  Future<void> _save(bool value) async {
    setState(() => _saving = true);
    try {
      if (!await _prefs.setOfferNextAction(value)) {
        throw StateError('Preference could not be saved.');
      }
      if (mounted) setState(() => _enabled = value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the customer workflow setting.')),
      );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    secondary: const Icon(Icons.person_add_alt_1, color: BriskersColors.customers),
    title: const Text('Offer the next action for new customers'),
    subtitle: const Text('After saving a customer and vehicle, offer a job, invoice, or estimate.'),
    value: _enabled ?? true,
    onChanged: _enabled == null || _saving ? null : _save,
  );
}
