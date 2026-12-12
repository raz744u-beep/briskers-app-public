import 'reports/owner_reports_screen.dart';
import '../core/invoice_attention_projection.dart';
import '../services/verified_invoice_close_events.dart';
import '../widgets/recent_records_card.dart';
import '../widgets/briskers_section_card.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/briskers_colors.dart';
import '../core/connection_mode.dart';
import '../core/supabase_config.dart';
import '../local/local_database_provider.dart';
import '../services/offline_recurring_repository.dart';
import '../services/local_financial_cache.dart';
import '../services/recurring_financial_projection.dart';
import '../services/briskers_api.dart';
import '../core/friday_closeout_schedule.dart';
import '../core/owner_report_models.dart';
import '../services/friday_closeout_preferences.dart';
import '../services/local_job_repository.dart';
import '../services/local_owner_reports.dart';
import '../services/local_shop_closeout.dart';
import '../services/local_payroll_repository.dart';
import '../services/owner_report_preferences.dart';
import '../services/local_document_repository.dart';
import '../services/local_document_detail_cache.dart';
import '../services/missing_invoice_expense_items.dart';
import '../services/offline_document_draft_service.dart';
import '../services/weather_service.dart';
import 'appointments/appointment_manage_screen.dart';
import 'customers/new_customer_screen.dart';
import 'customers/customer_detail_screen.dart';
import '../services/local_recent_records.dart';
import '../services/local_job_access_history.dart';
import '../services/local_customer_vehicle_identity.dart';
import '../widgets/owner_confirmation_dialog.dart';
import 'documents_screen.dart';
import 'expenses/expense_entry_screen.dart';
import 'expenses_screen.dart';
import 'jobs/blank_invoice_setup_screen.dart';
import 'jobs/estimate_job_setup_screen.dart';
import 'jobs/identifix_estimate_import_screen.dart';
import 'jobs/job_document_screen.dart';
import 'jobs/job_detail_screen.dart';
import 'payroll/mechanic_labor_screen.dart';
import 'payroll/owner_payroll_screen.dart';
import 'reports/shop_closeout_screen.dart';
import 'reports/owner_report_transactions_screen.dart';
import 'settings/employees_settings_screen.dart';
import 'settings/navigation_settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onCustomersTap,
    required this.onAppointmentsTap,
    required this.onJobsTap,
    required this.onInvoicesTap,
    required this.onMoreTap,
    required this.businessId,
    required this.roleCode,
    required this.jobsCount,
    this.appointmentsCount = 0,
    this.websiteAppointmentCount = 0,
    this.onWebsiteAppointmentsTap,
    this.customersNewCount = 0,
    this.estimatesOpenCount = 0,
    this.invoicesOpenCount = 0,
    this.attentionRefreshToken = 0,
    this.homeEntryToken = 0,
    this.estimatesNavigationBar,
    this.onOpenOwnerSection,
    this.dashboardReports,
    this.closeoutNow = DateTime.now,
    this.dashboardTasks,
    this.navigationColors = const {},
  });

  final VoidCallback onCustomersTap;
  final VoidCallback onAppointmentsTap;
  final VoidCallback onJobsTap;
  final VoidCallback onInvoicesTap;
  final VoidCallback onMoreTap;
  final String businessId;
  final String roleCode;
  final int jobsCount;
  final int appointmentsCount;
  final int websiteAppointmentCount;
  final VoidCallback? onWebsiteAppointmentsTap;
  final int customersNewCount;
  final int estimatesOpenCount;
  final int invoicesOpenCount;
  final int attentionRefreshToken;
  final int homeEntryToken;
  final Widget? estimatesNavigationBar;
  final ValueChanged<ShopNavigationSection>? onOpenOwnerSection;
  final LocalOwnerReports? dashboardReports;
  final DateTime Function() closeoutNow;
  final ValueListenable<DashboardTaskCounts?>? dashboardTasks;
  final Map<ShopNavigationSection, Color> navigationColors;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _recurringCatchUpRunning = false;
  StreamSubscription<(String, String)>? _recentSubscription;
  List<RecentRecord> _recent = const [];
  (String, String)? _recentScope;
  late final _closeoutReports = widget.dashboardReports ?? LocalOwnerReports();
  FridayCloseoutSchedule _closeoutSchedule = const FridayCloseoutSchedule();
  StreamSubscription<String>? _closeoutPreferencesChanges;
  Timer? _closeoutTimer;
  int _closeoutPreferencesRequest = 0;
  String? _closeoutFriday;
  String? _regularFriday;
  StreamSubscription<String>? _overviewPreferencesChanges;
  StreamSubscription<void>? _dashboardDataChanges;
  Future<OwnerQuickViewSnapshot?>? _quickViewRefresh;
  OwnerQuickViewSnapshot? _quickViewCached;
  Timer? _homeRefreshTimer;
  Future<void>? _dashboardReviewWork;
  bool _dashboardReviewPending = false;
  bool _dashboardVisible = false;
  bool _dashboardScrolling = false;
  int _dashboardReviewRequest = 0;
  int? _paymentsToReview;
  int? _invoiceCloseoutCount;
  int? _invoicesMissingExpenses;

  bool get _showFridayCloseout =>
      widget.roleCode == 'owner' && _closeoutFriday != null &&
      _regularFriday != _closeoutFriday;

  Future<void> _loadCloseoutPreferences() async {
    final request = ++_closeoutPreferencesRequest;
    if (widget.roleCode != 'owner') return;
    final preferences = FridayCloseoutPreferences(widget.businessId);
    try {
      final schedule = await preferences.load();
      final regularFriday = await preferences.regularFriday();
      if (!mounted || request != _closeoutPreferencesRequest) return;
      _closeoutSchedule = schedule;
      _regularFriday = regularFriday;
      _updateCloseoutWindow();
    } catch (_) {
      // Keep the last known schedule if device preferences cannot be read.
    }
  }

  void _updateCloseoutWindow() {
    _closeoutTimer?.cancel();
    final now = widget.closeoutNow();
    final window = _closeoutSchedule.window(now);
    final wasShowing = _showFridayCloseout;
    setState(() => _closeoutFriday = window.friday);
    if (wasShowing != _showFridayCloseout) {
      _dashboardScrolling = false;
      _scheduleHomeRefresh();
    }
    final nextChange = window.nextChange;
    if (nextChange != null) {
      _closeoutTimer = Timer(nextChange.difference(now), _updateCloseoutWindow);
    }
  }

  Future<void> _chooseDashboard({required bool regular}) async {
    final friday = _closeoutSchedule.window(widget.closeoutNow()).friday;
    if (friday == null) {
      _updateCloseoutWindow();
      return;
    }
    final preferences = FridayCloseoutPreferences(widget.businessId);
    final selection = regular ? friday : null;
    setState(() => _regularFriday = selection);
    _dashboardScrolling = false;
    _scheduleHomeRefresh();
    try {
      await preferences.showRegularFor(selection);
    } catch (_) {
      // The current Home view can still switch for the rest of this session.
    }
  }

  LocalRecentRecords? get _recentStore {
    final user = LocalJobAccessHistory.currentUserId;
    return user == null ? null : LocalRecentRecords(widget.businessId, user);
  }

  Future<void> _loadRecent() async {
    final store = _recentStore;
    if (store == null) return;
    final scope = (store.business, store.user);
    try {
      final rows = await store.load();
      final current = _recentStore;
      if (mounted && current != null && (current.business, current.user) == scope &&
          (_recentScope != scope || !listEquals(_recent, rows))) {
        setState(() { _recent = rows; _recentScope = scope; });
      }
    } catch (_) {
      // The Home navigation remains available if device history is unreadable.
    }
  }

  Future<void> _clearRecent() async {
    final store = _recentStore;
    if (store == null) return;
    final clear = await showDialog<bool>(
      context: context,
      builder: (_) => const OwnerConfirmationDialog(
        title: 'Clear Recently Viewed?',
        sections: [Text('Clear the shortcuts from this device.')],
        confirm: 'Clear History',
        destructive: true,
      ),
    );
    if (clear != true || !mounted || _recentStore?.user != store.user ||
        widget.businessId != store.business) {
      return;
    }
    try {
      await store.clear();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not clear Recently Viewed.')),
        );
      }
    }
  }

  Future<void> _openRecent(RecentRecord record) async {
    if (record.kind == RecentRecordKind.customer) {
      final id = await LocalCustomerVehicleIdentity(localDatabase)
          .resolve(widget.businessId, record.id);
      if (!mounted || id == null) return;
      await Navigator.push<void>(context, MaterialPageRoute(
        builder: (_) => CustomerDetailScreen(
          businessId: widget.businessId, customerId: id, roleCode: widget.roleCode,
          sharedBottomNavigationBar: widget.estimatesNavigationBar,
        ),
      ));
    } else if (record.kind == RecentRecordKind.job) {
      await Navigator.push<void>(context, MaterialPageRoute(
        builder: (_) => JobDetailScreen(
          businessId: widget.businessId, jobId: record.id, roleCode: widget.roleCode,
          bottomNavigationBar: widget.estimatesNavigationBar,
        ),
      ));
    } else {
      await _openDocument(record.id);
    }
  }

  Widget _recentlyViewed() {
    final store = _recentStore;
    if (store == null || _recentScope != (store.business, store.user)) {
      return const SizedBox.shrink();
    }
    return RecentRecordsCard(
      key: ValueKey((store.business, store.user)),
      records: _recent,
      neutralHeader: widget.roleCode == 'owner',
      onOpen: (record) => unawaited(_openRecent(record)),
      onClear: () => unawaited(_clearRecent()),
    );
  }

  Future<void> _catchUpRecurring() async {
    if (_recurringCatchUpRunning || widget.roleCode != 'owner') return;
    _recurringCatchUpRunning = true;
    try {
      final user = supabase.auth.currentUser?.id;
      if (user == null) return;
      final business = widget.businessId;
      bool allowed() => mounted && widget.businessId == business &&
          widget.roleCode == 'owner' && supabase.auth.currentUser?.id == user;
      final repository = OfflineRecurringRepository(database: localDatabase,
        businessId: business, userId: user,
        currentUserId: () => supabase.auth.currentUser?.id,
        canRead: allowed, canWrite: allowed,
        projectOccurrence: RecurringFinancialProjection(business).call);
      // Same local calendar convention used by the shop's expense entry screen.
      // This only processes previously saved rules and never opens the network.
      final date = OfflineRecurringRepository.dateText(DateTime.now());
      final cache=LocalFinancialCache();
      for(final row in await cache.loadTransactions(business)) {
        if(row['recurring_rule_id']==null || row['recurring_occurrence_date']==null)continue;
        final detail = await cache.loadTransactionForEdit(
          business, row['id'].toString(), savedSummary: row,
        );
        if(detail!=null) {
          try { await repository.adoptSavedExpense(detail); } on ArgumentError { continue; }
        }
      }
      await repository.generateThrough(date);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content:
          Text('Recurring expenses need review: $error')));
      }
    } finally { _recurringCatchUpRunning = false; }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_catchUpRecurring());
      if (widget.roleCode == 'owner') _updateCloseoutWindow();
      _scheduleDashboardReview();
    }
  }

  static const _api = BriskersApi();
  final LocalJobRepository _localJobs = LocalJobRepository();
  final LocalDocumentRepository _localDocuments = LocalDocumentRepository();
  final OfflineDocumentDraftService _offlineDocumentDraft =
      OfflineDocumentDraftService();
  final BriskersWeatherService _weatherService = BriskersWeatherService();

  String? _expandedSection;
  Map<String, dynamic> _attention = const {};
  StreamSubscription<VerifiedInvoiceClosed>? _invoiceClosures;
  int _attentionLifecycleEpoch = 0;
  bool _attentionLoading = false;
  bool _attentionRefreshQueued = false;
  // In Auto keep the last authorized server counts visible while refreshing.
  // A temporary local count may legitimately differ until reconciliation.
  bool _attentionServerVerified = false;
  BriskersWeatherSnapshot? _weather;
  bool _weatherLoading = false;
  bool _weatherRefreshQueued = false;

  final Map<String, GlobalKey> _drawerKeys = {
    'customers': GlobalKey(),
    'appointments': GlobalKey(),
    'estimates': GlobalKey(),
    'invoices': GlobalKey(),
    'expenses': GlobalKey(),
  };

  @override
  void initState() {
    super.initState();
    _closeoutPreferencesChanges = FridayCloseoutPreferences.changes.listen((business) {
      if (business == widget.businessId) unawaited(_loadCloseoutPreferences());
    });
    _overviewPreferencesChanges =
        OwnerReportPreferences.overviewChanges.listen((business) {
      if (business == widget.businessId) {
        _dashboardReviewRequest++;
        _quickViewRefresh = null;
        _scheduleDashboardReview();
      }
    });
    unawaited(_loadCloseoutPreferences());
    _watchDashboardData();
    _recentSubscription = LocalRecentRecords.changes.listen((scope) {
      if (scope == (widget.businessId, LocalJobAccessHistory.currentUserId)) {
        unawaited(_loadRecent());
      }
    });
    unawaited(_loadRecent());
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_catchUpRecurring());
    });
    _invoiceClosures = VerifiedInvoiceCloseEvents.changes.listen((event) {
      if (!mounted || event.businessId != widget.businessId) return;
      ++_attentionLifecycleEpoch;
      _publishAttention(withoutClosedAttentionInvoices(_attention, {event.invoiceId}));
      _queueAttentionRefresh();
    });
    _queueAttentionRefresh();
    _scheduleDashboardReview();
    _loadWeather();
    BriskersConnectionModeController.instance.addListener(_onConnectionMode);
  }

  void _watchDashboardData() {
    unawaited(_dashboardDataChanges?.cancel());
    _dashboardDataChanges = widget.roleCode == 'owner'
        ? _closeoutReports.changes().listen((_) => _scheduleDashboardReview())
        : null;
  }

  void _onConnectionMode() {
    if (mounted) _queueAttentionRefresh();
  }

  @override
  void dispose() {
    _closeoutTimer?.cancel();
    _homeRefreshTimer?.cancel();
    unawaited(_closeoutPreferencesChanges?.cancel());
    unawaited(_overviewPreferencesChanges?.cancel());
    unawaited(_dashboardDataChanges?.cancel());
    unawaited(_recentSubscription?.cancel());
    unawaited(_invoiceClosures?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    BriskersConnectionModeController.instance.removeListener(_onConnectionMode);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (_dashboardVisible == visible) return;
    _dashboardVisible = visible;
    if (!visible) {
      _dashboardScrolling = false;
      _homeRefreshTimer?.cancel();
    } else {
      _scheduleHomeRefresh();
    }
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final enteredHome = oldWidget.homeEntryToken != widget.homeEntryToken;
    if (enteredHome && !_weatherLoading &&
        !BriskersConnectionModeController.instance.forceOffline) {
      final fetchedAt = _weather?.fetchedAt;
      _weatherRefreshQueued = fetchedAt == null ||
          DateTime.now().difference(fetchedAt) >= BriskersWeatherService.cacheLifetime;
    }
    if (oldWidget.businessId != widget.businessId) {
      unawaited(_loadRecent());
      unawaited(_loadWeather());
    }
    if (oldWidget.businessId != widget.businessId || oldWidget.roleCode != widget.roleCode) {
      unawaited(_catchUpRecurring());
      _closeoutTimer?.cancel();
      _closeoutSchedule = const FridayCloseoutSchedule();
      _closeoutFriday = null;
      _regularFriday = null;
      unawaited(_loadCloseoutPreferences());
    }
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.roleCode != widget.roleCode) {
      _watchDashboardData();
      // Never reuse another shop's or permission group's attention data.
      _attention = const {};
      _attentionServerVerified = false;
    }
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.roleCode != widget.roleCode) {
      _dashboardReviewRequest++;
      _dashboardReviewPending = false;
      _homeRefreshTimer?.cancel();
      _quickViewCached = null;
      _quickViewRefresh = null;
      _paymentsToReview = null;
      _invoiceCloseoutCount = null;
      _invoicesMissingExpenses = null;
    }
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.roleCode != widget.roleCode ||
        oldWidget.invoicesOpenCount != widget.invoicesOpenCount ||
        oldWidget.attentionRefreshToken != widget.attentionRefreshToken) {
      _scheduleDashboardReview();
    }
    if ((enteredHome && !BriskersConnectionModeController.instance.forceOffline) ||
        oldWidget.businessId != widget.businessId ||
        oldWidget.roleCode != widget.roleCode ||
        oldWidget.jobsCount != widget.jobsCount ||
        oldWidget.appointmentsCount != widget.appointmentsCount ||
        oldWidget.invoicesOpenCount != widget.invoicesOpenCount ||
        oldWidget.attentionRefreshToken != widget.attentionRefreshToken) {
      _queueAttentionRefresh();
    }
  }

  bool get _canManage =>
      widget.roleCode == 'owner' ||
      widget.roleCode == 'manager' ||
      widget.roleCode == 'office';

  bool get _allowRecurring =>
      widget.roleCode == 'owner' || widget.roleCode == 'manager';

  IconData _weatherIcon(String key) {
    switch (key) {
      case 'sunny':
        return Icons.wb_sunny_outlined;
      case 'partly_cloudy':
        return Icons.wb_cloudy_outlined;
      case 'rain':
        return Icons.grain_outlined;
      case 'storm':
        return Icons.thunderstorm_outlined;
      case 'snow':
        return Icons.ac_unit_outlined;
      case 'fog':
        return Icons.foggy;
      default:
        return Icons.cloud_outlined;
    }
  }

  Future<void> _loadWeather({bool forceRefresh = false}) async {
    if (_weatherLoading) return;
    _weatherLoading = true;

    try {
      final cached = await _weatherService.loadCached(widget.businessId);
      if (mounted && cached != null) {
        setState(() => _weather = cached);
      }

      final weather = await _weatherService.load(
        widget.businessId,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() => _weather = weather ?? _weather);
    } finally {
      _weatherLoading = false;
      if (mounted) setState(() {});
    }
  }

  int _attentionCount(String key) => _snapshotCount(_attention, key);

  static int _snapshotCount(Map<String, dynamic> snapshot, String key) {
    final counts = snapshot['counts'];
    if (counts is! Map) return 0;
    return int.tryParse(counts[key]?.toString() ?? '') ?? 0;
  }

  void _publishAttention(Map<String, dynamic> snapshot) {
    final changed = const [
      'appointment_requests',
      'pending_close_invoices',
      'unassigned_jobs',
      'unread_messages',
    ].any((key) => _attentionCount(key) != _snapshotCount(snapshot, key));
    // Shortcuts read the newest rows when tapped, even if the badge is unchanged.
    _attention = snapshot;
    if (changed) setState(() {});
  }

  List<Map<String, dynamic>> _attentionItems(String key) {
    final raw = _attention[key];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  void _queueAttentionRefresh() {
    _attentionRefreshQueued = true;
    _scheduleHomeRefresh();
  }

  Future<void> _loadAttention() async {
    if (_attentionLoading || !_dashboardVisible || _dashboardScrolling) {
      _attentionRefreshQueued = true;
      return;
    }
    _attentionRefreshQueued = false;
    _attentionLoading = true;
    final businessId = widget.businessId;
    final roleCode = widget.roleCode;
    final lifecycleEpoch = _attentionLifecycleEpoch;
    bool sameScope() => mounted && widget.businessId == businessId &&
        widget.roleCode == roleCode && lifecycleEpoch == _attentionLifecycleEpoch;

    try {
      final localJobs = await _localJobs.unassignedOpenJobs(
        businessId,
        limit: 25,
      );
      final localCount =
          await _localJobs.unassignedOpenJobCount(businessId);
      final localPending = await _localDocuments.pendingCloseAttention(
        businessId,
      );
      if (!sameScope()) return;

      final currentCounts = _attention['counts'] is Map
          ? Map<String, dynamic>.from(_attention['counts'] as Map)
          : <String, dynamic>{};
      final localSnapshot = Map<String, dynamic>.from(_attention)
        ..['unassigned_jobs'] = localJobs
        ..['pending_close_invoices'] = localPending['items']
        ..['counts'] = {
          ...currentCounts,
          'unassigned_jobs': localCount,
          'pending_close_invoices': localPending['count'],
        };

      final connection = BriskersConnectionModeController.instance;
      if (connection.forceOffline || !_attentionServerVerified) {
        // First visit / Force Offline: saved authorized counts are usable.
        // On later Auto visits do not flash a provisional local number before
        // the server confirms whether Pending Close actually changed.
        _publishAttention(localSnapshot);
      }
      if (connection.forceOffline) return;

      try {
        final data = await _api.needsAttention(businessId)
            .timeout(const Duration(seconds: 8));
        if (!sameScope() || connection.forceOffline) return;
        _attentionServerVerified = true;
        final projected = await _localDocuments.projectPendingCloseAttention(businessId, data);
        if (!sameScope() || connection.forceOffline) return;
        _publishAttention(projected);
      } catch (_) {
        if (!sameScope() || connection.forceOffline) return;
        // Preserve the last verified server snapshot if an Auto refresh fails.
        // Before the first verification the local snapshot is already visible.
      }
    } finally {
      _attentionLoading = false;
      if (_attentionRefreshQueued) _scheduleHomeRefresh();
    }
  }

  String _attentionTitle(String key) {
    switch (key) {
      case 'appointment_requests':
        return 'Appointment Requests';
      case 'pending_close_invoices':
        return 'Ready to Close';
      case 'unassigned_jobs':
        return 'Unassigned Jobs';
      case 'unread_messages':
        return 'Unread Messages';
      default:
        return 'Needs Attention';
    }
  }

  IconData _attentionIcon(String key) {
    switch (key) {
      case 'appointment_requests':
        return Icons.calendar_month_outlined;
      case 'pending_close_invoices':
        return Icons.receipt_long_outlined;
      case 'unassigned_jobs':
        return Icons.build_outlined;
      case 'unread_messages':
        return Icons.chat_bubble_outline;
      default:
        return Icons.warning_amber_rounded;
    }
  }

  Future<void> _openAttentionJob(Map<String, dynamic> item) async {
    final id = item['id']?.toString() ?? '';
    if (id.isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDetailScreen(
          businessId: widget.businessId,
          jobId: id,
          roleCode: widget.roleCode,
          bottomNavigationBar: widget.estimatesNavigationBar,
        ),
      ),
    );
    if (mounted) _queueAttentionRefresh();
  }

  Future<void> _showAttentionCategory(String key) async {
    if (key == 'unread_messages') {
      final count = _attentionCount(key);
      if (count <= 0) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Chat read/unread tracking will be connected when the Chat section is built.',
            ),
          ),
        );
        return;
      }
      widget.onMoreTap();
      return;
    }

    final items = _attentionItems(key);
    if (items.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No ${_attentionTitle(key).toLowerCase()} right now.',
          ),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.72,
          child: Column(
            children: [
              ListTile(
                leading: Icon(_attentionIcon(key)),
                title: Text(
                  _attentionTitle(key),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                trailing: Text(
                  '${_attentionCount(key)}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final item = items[index];

                    if (key == 'appointment_requests') {
                      final customer =
                          item['customer_name']?.toString() ?? 'Customer';
                      final vehicle = item['vehicle']?.toString() ?? '';
                      final description =
                          item['description']?.toString() ?? '';
                      final preferred = DateTime.tryParse(
                        item['preferred_start']?.toString() ?? '',
                      )?.toLocal();
                      final date = preferred == null
                          ? ''
                          : DateFormat('MMM d, yyyy • h:mm a')
                              .format(preferred);
                      return ListTile(
                        leading: const Icon(Icons.pending_actions_outlined),
                        title: Text(customer),
                        subtitle: Text(
                          <String>[
                            if (vehicle.isNotEmpty) vehicle,
                            if (date.isNotEmpty) date,
                            if (description.isNotEmpty) description,
                          ].join(' • '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          widget.onAppointmentsTap();
                        },
                      );
                    }

                    if (key == 'pending_close_invoices') {
                      final number =
                          item['document_number']?.toString() ?? '';
                      final customer =
                          item['customer_name']?.toString() ?? 'Customer';
                      final vehicle = item['vehicle']?.toString() ?? '';
                      final job = item['job_number']?.toString() ?? '';
                      return ListTile(
                        leading: const Icon(
                          Icons.receipt_long_outlined,
                          color: BriskersColors.invoices,
                        ),
                        title: Text(
                          number.isEmpty ? 'Invoice' : 'Invoice #$number',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          <String>[
                            customer,
                            if (vehicle.isNotEmpty) vehicle,
                            if (job.isNotEmpty) 'Job $job',
                          ].join(' • '),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          Navigator.pop(sheetContext);
                          final id = item['id']?.toString() ?? '';
                          if (id.isNotEmpty) await _openDocument(id);
                        },
                      );
                    }

                    final number = item['job_number']?.toString() ?? '';
                    final customer =
                        item['customer_name']?.toString() ?? 'Customer';
                    final vehicle = item['vehicle']?.toString() ?? '';
                    final title = item['title']?.toString() ?? '';
                    return ListTile(
                      leading: const Icon(
                        Icons.build_outlined,
                        color: BriskersColors.jobs,
                      ),
                      title: Text(
                        <String>[
                          if (number.isNotEmpty) number,
                          customer,
                        ].join(' • '),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        <String>[
                          if (vehicle.isNotEmpty) vehicle,
                          if (title.isNotEmpty) title,
                        ].join(' • '),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () async {
                        Navigator.pop(sheetContext);
                        await _openAttentionJob(item);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good Morning';
    if (hour < 18) return 'Good Afternoon';
    return 'Good Evening';
  }

  void _toggleSection(String section) {
    final opening = _expandedSection != section;
    setState(() {
      _expandedSection = opening ? section : null;
    });

    if (!opening) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final drawerContext = _drawerKeys[section]?.currentContext;
      if (drawerContext == null) return;
      Scrollable.ensureVisible(
        drawerContext,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        alignment: 0.52,
      );
    });
  }

  Future<Map<String, dynamic>?> _pickActiveJob(String title) async {
    List<Map<String, dynamic>> jobs;
    try {
      jobs = await _localJobs.listJobs(widget.businessId, limit: 100);
    } catch (_) {
      jobs = const [];
    }

    jobs = jobs
        .where((job) {
          final status = job['status']?.toString() ?? '';
          return status != 'completed' && status != 'cancelled';
        })
        .toList();

    if (!mounted) return null;
    if (jobs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There are no active jobs to select.')),
      );
      return null;
    }

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.68,
          child: Column(
            children: [
              ListTile(
                title: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                subtitle: const Text('Select the job to continue'),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.separated(
                  itemCount: jobs.length,
                  separatorBuilder: (_, _) => const Divider(
                    height: 1,
                    indent: 56,
                  ),
                  itemBuilder: (_, index) {
                    final job = jobs[index];
                    final number = job['job_number']?.toString() ?? '';
                    final customer =
                        job['customer_name']?.toString() ?? 'Customer';
                    final vehicle = job['vehicle']?.toString() ?? '';
                    final titleText = job['title']?.toString() ?? '';
                    return ListTile(
                      leading: const Icon(Icons.build_outlined),
                      title: Text(
                        <String>[
                          if (number.isNotEmpty) number,
                          customer,
                        ].join(' • '),
                      ),
                      subtitle: Text(
                        <String>[
                          if (vehicle.isNotEmpty) vehicle,
                          if (titleText.isNotEmpty) titleText,
                        ].join(' • '),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(sheetContext, job),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<Map<String, dynamic>?> _chooseEstimateJob(String title) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                title,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              subtitle: const Text(
                'Use an existing Job or create a new Pending approval Job.',
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.build_outlined,
                color: BriskersColors.jobs,
              ),
              title: const Text('Existing Job'),
              subtitle: const Text('Select one of the active jobs'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'existing'),
            ),
            ListTile(
              leading: const Icon(
                Icons.add_circle_outline,
                color: BriskersColors.estimates,
              ),
              title: const Text('New Job for Estimate'),
              subtitle: const Text('Select customer, vehicle and brief title'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'new'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || choice == null) return null;
    if (choice == 'existing') {
      return _pickActiveJob(title);
    }

    if (BriskersConnectionModeController.instance.forceOffline) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Creating a brand-new Job still requires a connection. '
            'Select Existing Job to create an estimate offline.',
          ),
        ),
      );
      return null;
    }

    return Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => EstimateJobSetupScreen(
          businessId: widget.businessId,
        ),
      ),
    );
  }

  void _openOwnerSection(ShopNavigationSection section) {
    final open = widget.onOpenOwnerSection;
    if (open != null) {
      open(section);
      return;
    }
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => section == ShopNavigationSection.reports
          ? OwnerReportsScreen(businessId: widget.businessId, isOwner: widget.roleCode == 'owner',
              sharedBottomNavigationBar: widget.estimatesNavigationBar)
          : section == ShopNavigationSection.employees
          ? EmployeesSettingsScreen(
              businessId: widget.businessId,
              isOwner: true,
              sharedBottomNavigationBar: widget.estimatesNavigationBar,
            )
          : OwnerPayrollScreen(
              businessId: widget.businessId,
              globalTasks: section == ShopNavigationSection.tasks,
              reportsOnly: section == ShopNavigationSection.reports,
              sharedBottomNavigationBar: widget.estimatesNavigationBar,
            ),
    ));
  }

  Future<void> _openDocument(String documentId, {
    bool freshlyCreated = false,
  }) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => JobDocumentScreen(
          sharedBottomNavigationBar: widget.estimatesNavigationBar,
          roleCode: widget.roleCode,
          businessId: widget.businessId,
          documentId: documentId,
          isOwner: widget.roleCode == 'owner',
          canManageExpenses: _canManage,
          freshlyCreated: freshlyCreated,
        ),
      ),
    );
    if (mounted) _queueAttentionRefresh();
  }

  Future<void> _createEstimate() async {
    if (!_canManage) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle:true,
      builder:(sheetContext)=> SafeArea(child:Column(
        mainAxisSize:MainAxisSize.min,
        children:[
          const ListTile(title:Text('New Estimate')),
          ListTile(
            leading:const Icon(Icons.note_add_outlined),
            title:const Text('New Estimate'),
            subtitle:const Text('No Job until converted to invoice'),
            onTap:()=>Navigator.pop(sheetContext,'standalone'),
          ),
          ListTile(
            leading:const Icon(Icons.build_outlined),
            title:const Text('Existing Job'),
            onTap:()=>Navigator.pop(sheetContext,'existing'),
          ),
        ],
      )),
    );
    if (!mounted || choice == null) return;
    if (choice == 'standalone') {
      final documentId=await Navigator.push<String>(
        context,
        MaterialPageRoute(builder:(_)=>BlankInvoiceSetupScreen(
          businessId:widget.businessId,kind:'estimate',
        )),
      );
      if (!mounted || documentId==null || documentId.isEmpty) return;
      await _openDocument(documentId);
      return;
    }
    final job = await _pickActiveJob('New Estimate');
    if (job == null || !mounted) return;
    final jobId = job['id']?.toString() ?? '';
    if (jobId.isEmpty) return;

    try {
      final documentId =
          await _offlineDocumentDraft.createEstimate(
                  widget.businessId,
                  jobId,
                );
      if (!mounted) return;
      await _openDocument(documentId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create estimate: $error')),
      );
    }
  }

  Future<void> _scanEstimate({
    required String sourceType,
    required String title,
  }) async {
    if (!_canManage) return;
    final job = await _chooseEstimateJob(title);
    if (job == null || !mounted) return;
    final jobId = job['id']?.toString() ?? '';
    if (jobId.isEmpty) return;

    final documentId = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => IdentifixEstimateImportScreen(
          businessId: widget.businessId,
          jobId: jobId,
          customerName:
              job['customer_name']?.toString().trim().isNotEmpty == true
                  ? job['customer_name'].toString()
                  : 'Customer',
          vehicle: job['vehicle']?.toString() ?? '',
          sourceType: sourceType,
        ),
      ),
    );

    if (!mounted || documentId == null || documentId.isEmpty) return;
    await _openDocument(documentId);
  }

  Future<void> _scanIdentifixEstimate() => _scanEstimate(
        sourceType: 'identifix',
        title: 'Scan from Identifix',
      );

  Future<void> _scanHandwrittenEstimate() => _scanEstimate(
        sourceType: 'handwritten',
        title: 'Scan Handwritten Estimate',
      );

  Future<void> _createInvoice() async {
    if (!_canManage) return;

    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'New Invoice',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              subtitle: Text(
                'Use an existing Job or create a new invoice for a customer.',
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.build_outlined,
                color: BriskersColors.jobs,
              ),
              title: const Text('Existing Job'),
              subtitle: const Text('Select one of the active jobs'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'job'),
            ),
            ListTile(
              leading: const Icon(
                Icons.receipt_long_outlined,
                color: BriskersColors.invoices,
              ),
              title: const Text('New Invoice'),
              subtitle: const Text('Start a new invoice and choose a customer.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'blank'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || choice == null) return;

    if (choice == 'blank') {
      final invoiceId = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder: (_) => BlankInvoiceSetupScreen(
            businessId: widget.businessId,
          ),
        ),
      );
      if (!mounted || invoiceId == null || invoiceId.isEmpty) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => JobDocumentScreen(
            sharedBottomNavigationBar: widget.estimatesNavigationBar,
            roleCode: widget.roleCode,
            businessId: widget.businessId,
            documentId: invoiceId,
            isOwner: widget.roleCode == 'owner',
            canManageExpenses: _canManage,
            freshlyCreated: true,
            initialAction: 'edit',
          ),
        ),
      );
      return;
    }

    final job = await _pickActiveJob('New Invoice');
    if (job == null || !mounted) return;
    final jobId = job['id']?.toString() ?? '';
    if (jobId.isEmpty) return;

    try {
      final documentId = await _api.createInvoice(widget.businessId, jobId);
      if (!mounted) return;
      await _openDocument(documentId, freshlyCreated: true);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create invoice: $error')),
      );
    }
  }

  Future<void> _viewEstimates() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentsScreen(
          businessId: widget.businessId,
          kind: 'estimate',
          roleCode: widget.roleCode,
          sharedBottomNavigationBar: widget.estimatesNavigationBar,
          onPrimaryDestinationSelected: (index) {
            Navigator.of(context).pop();
            switch (index) {
              case 1:
                widget.onCustomersTap();
              case 2:
                widget.onAppointmentsTap();
              case 3:
                widget.onJobsTap();
              case 4:
                widget.onInvoicesTap();
              case 5:
                widget.onMoreTap();
            }
          },
          isOwner: widget.roleCode == 'owner',
          canManageExpenses: _canManage,
        ),
      ),
    );
  }

  Future<void> _newAppointment() async {
    if (!_canManage) return;
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AppointmentManageScreen(
          businessId: widget.businessId,
        ),
      ),
    );
  }

  Future<void> _viewExpenses() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpensesScreen(
          businessId: widget.businessId,
          roleCode: widget.roleCode,
        ),
      ),
    );
  }

  Future<void> _newExpense({bool scan = false}) async {
    if (!_canManage) return;
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ExpenseEntryScreen(
          businessId: widget.businessId,
          initialDirection: 'expense',
          allowRecurring: _allowRecurring,
          autoScanReceipt: scan,
        ),
      ),
    );
  }

  Future<void> _quickExpense() async {
    if (!_canManage) return;

    try {
      final data = await _api.transactionOptions(widget.businessId);
      final templates = List<dynamic>.from(
        data['quick_templates'] ?? const <dynamic>[],
      )
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .where((row) => row['direction']?.toString() == 'expense')
          .toList();

      if (!mounted) return;
      if (templates.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No quick expense templates are defined yet. Add them in Settings.',
            ),
          ),
        );
        return;
      }

      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text(
                  'Quick Expense',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              ...templates.map(
                (item) => ListTile(
                  leading: const Icon(Icons.bolt_outlined),
                  title: Text(item['name']?.toString() ?? ''),
                  subtitle: Text(
                    <String>[
                      if ((item['vendor']?.toString() ?? '').isNotEmpty)
                        item['vendor'].toString(),
                      if ((item['category']?.toString() ?? '').isNotEmpty)
                        item['category'].toString(),
                      if ((item['account']?.toString() ?? '').isNotEmpty)
                        item['account'].toString(),
                    ].join(' • '),
                  ),
                  onTap: () => Navigator.pop(sheetContext, item),
                ),
              ),
            ],
          ),
        ),
      );

      if (!mounted || selected == null) return;
      await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ExpenseEntryScreen(
            businessId: widget.businessId,
            initialDirection: 'expense',
            quickTemplate: selected,
            allowRecurring: _allowRecurring,
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load quick expenses: $error')),
      );
    }
  }

  void _scheduleDashboardReview() {
    if (!mounted || widget.roleCode != 'owner' || widget.businessId.isEmpty) {
      return;
    }
    _dashboardReviewPending = true;
    _scheduleHomeRefresh();
  }

  void _scheduleHomeRefresh() {
    _homeRefreshTimer?.cancel();
    if (!mounted || !_dashboardVisible || _dashboardScrolling || _showFridayCloseout) return;
    final attentionReady = _attentionRefreshQueued && !_attentionLoading;
    final financialReady = _dashboardReviewWork == null && _dashboardReviewPending;
    if (!attentionReady && !financialReady && !_weatherRefreshQueued) return;
    // Returning Home can queue several database reads together. Give the
    // restored list time to respond before running any of those reads.
    _homeRefreshTimer = Timer(const Duration(milliseconds: 350), () {
      if (!_dashboardVisible || _dashboardScrolling || _showFridayCloseout) return;
      if (_attentionRefreshQueued && !_attentionLoading) {
        unawaited(_loadAttention());
      }
      if (_weatherRefreshQueued) {
        _weatherRefreshQueued = false;
        unawaited(_loadWeather());
      }
      if (_dashboardReviewPending && _dashboardReviewWork == null) {
        unawaited(_startDashboardReview());
      }
    });
  }

  bool _onDashboardScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _dashboardScrolling = true;
      _homeRefreshTimer?.cancel();
    } else if (notification is ScrollEndNotification) {
      _dashboardScrolling = false;
      _scheduleHomeRefresh();
    }
    return false;
  }

  Future<void> _startDashboardReview() {
    final active = _dashboardReviewWork;
    if (active != null) return active;
    _dashboardReviewPending = false;
    final work = _loadDashboardReviewCounts().whenComplete(() {
      _dashboardReviewWork = null;
      _scheduleHomeRefresh();
    });
    _dashboardReviewWork = work;
    return work;
  }

  Future<void> _loadDashboardReviewCounts() async {
    final request = ++_dashboardReviewRequest;
    final business = widget.businessId;
    if (widget.roleCode != 'owner' || business.isEmpty) return;

    final report = _closeoutReports.load(business, isOwner: true);
    _quickViewRefresh = _prepareDashboardQuickView(report, business, request);

    Future<int?> payments() async {
      try {
        final data = await report;
        if (data.readIssues.contains('Saved financial records could not be read.')) {
          return null;
        }
        return OwnerReportPeriod(
          data,
          ReportPeriod.preset('thisYear', DateTime.now()),
          ReportTransactionBasis.payments,
          includeBalances: false,
        ).paymentsNeedingReview.length;
      } catch (_) {
        return null;
      }
    }

    Future<int?> expenses() async {
      try {
        final database = _localDocuments.database;
        final rows = await _localDocuments.listByKind(business, kind: 'invoice');
        final index = await LocalFinancialCache(database: database)
            .savedInvoiceExpenseIndex(business);
        final review = await SavedMissingExpenseReview(
          LocalDocumentDetailCache(database: database),
        ).load(business, rows, index, SavedMissingExpenseReview.defaultRange);
        return review.items.values.where((items) => items.isNotEmpty).length;
      } catch (_) {
        return null;
      }
    }

    Future<void> invoiceCloseout() async {
      int? count;
      try {
        final data = await report;
        final review = await LocalShopCloseout(_closeoutReports)
            .reviewInvoices(data, isOwner: true);
        if (review.available) count = review.ready.length + review.verify.length;
      } catch (_) {
        // Unreadable saved coverage is represented by an unavailable badge.
      }
      if (mounted && request == _dashboardReviewRequest &&
          _invoiceCloseoutCount != count) {
        setState(() => _invoiceCloseoutCount = count);
      }
    }

    final review = invoiceCloseout();
    final (paymentCount, expenseCount) = await (payments(), expenses()).wait;
    if (mounted && request == _dashboardReviewRequest &&
        (paymentCount != _paymentsToReview || expenseCount != _invoicesMissingExpenses)) {
      setState(() {
        _paymentsToReview = paymentCount;
        _invoicesMissingExpenses = expenseCount;
      });
    }
    await review;
  }

  Future<OwnerQuickViewSnapshot?> _prepareDashboardQuickView(
    Future<OwnerReportData> report,
    String business,
    int request,
  ) async {
    final preferences = OwnerReportPreferences(business);
    bool sameOwnerScope() => mounted &&
        widget.roleCode == 'owner' &&
        widget.businessId == business;
    try {
      final (data, metrics, period) = await (
        report,
        preferences.tiles(),
        preferences.period(DateTime.now()),
      ).wait;
      if (!sameOwnerScope()) return null;
      if (request != _dashboardReviewRequest) return await _quickViewRefresh;
      if (data.readIssues.contains('Saved financial records could not be read.')) {
        return _quickViewCached;
      }
      return _quickViewCached = OwnerReportsScreen.prepareQuickView(
        data, metrics, period,
      );
    } catch (_) {
      if (!sameOwnerScope()) return null;
      if (request != _dashboardReviewRequest) return _quickViewRefresh;
      return _quickViewCached;
    }
  }

  Future<OwnerQuickViewSnapshot?> _quickViewOnDemand(String business) async {
    while (mounted && widget.roleCode == 'owner' && widget.businessId == business) {
      final refresh = _quickViewRefresh;
      if (refresh != null) return refresh;
      final work = _startDashboardReview();
      final started = _quickViewRefresh;
      if (started != null) return started;
      await work;
    }
    return null;
  }

  Future<void> _openFinancialQuickView() async {
    if (widget.roleCode != 'owner' || widget.businessId.isEmpty) return;
    final business = widget.businessId;
    final refresh = _quickViewRefresh ?? _quickViewOnDemand(business);
    await OwnerReportsScreen.showQuickView(
      context,
      snapshot: refresh,
      cached: _quickViewCached,
      reload: () => _closeoutReports.load(
        business,
        isOwner: mounted && widget.roleCode == 'owner' && widget.businessId == business,
      ),
      sharedBottomNavigationBar: widget.estimatesNavigationBar,
    );
    if (mounted && widget.businessId == business && _quickViewCached == null &&
        _dashboardReviewWork == null) {
      // A failed first read can be retried the next time Quick View is opened.
      _quickViewRefresh = null;
    }
  }

  Future<void> _openMissingExpenseReview() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentsScreen(
          businessId: widget.businessId,
          kind: 'invoice',
          roleCode: widget.roleCode,
          isOwner: true,
          canManageExpenses: _canManage,
          withoutExpenses: true,
          sharedBottomNavigationBar: widget.estimatesNavigationBar,
        ),
      ),
    );
    if (mounted) _scheduleDashboardReview();
  }

  Future<void> _openInvoiceCloseout() async {
    if (widget.roleCode != 'owner') return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => ShopCloseoutScreen(
        businessId: widget.businessId,
        isOwner: true,
        reports: _closeoutReports,
        bottomNavigationBar: widget.estimatesNavigationBar,
        invoicesOnly: true,
      ),
    ));
    if (mounted) _scheduleDashboardReview();
  }

  Future<void> _openPaymentReconciliation() async {
    final business = widget.businessId;
    final period = ReportPeriod.preset('thisYear', DateTime.now());
    Future<OwnerReportData> load() => _closeoutReports.load(business, isOwner: true);
    final snapshot = load();
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
      FutureBuilder<OwnerReportData>(future: snapshot, builder: (context, state) {
        final data = state.data;
        if (data != null) {
          return OwnerReportTransactionsScreen(
            businessId: business,
            isOwner: true,
            data: data,
            period: period,
            initialBasis: ReportTransactionBasis.payments,
            showReconciliation: true,
            reload: load,
            onSetPaymentMatch: (match, confirm) => _closeoutReports.authorizePaymentMatch(
              business, match, confirm: confirm,
              isCurrentOwner: () => mounted && widget.roleCode == 'owner' && widget.businessId == business,
            ),
            sharedBottomNavigationBar: widget.estimatesNavigationBar,
          );
        }
        return Scaffold(
          appBar: AppBar(title: const Text('Payment reconciliation')),
          body: Center(child: state.hasError
              ? const Text('Could not read the saved payment records.')
              : const CircularProgressIndicator()),
        );
      }),
    ));
    if (mounted) _scheduleDashboardReview();
  }

  void _openDashboardTasks({bool general = false, String status = 'Active', bool overdue = false}) {
    if (widget.roleCode != 'owner' || !OwnerPayrollScreen.enabled) return;
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => OwnerPayrollScreen(
        businessId: widget.businessId,
        globalTasks: true,
        initialGeneralTasks: general,
        initialTaskStatus: status,
        overdueTasks: overdue,
        sharedBottomNavigationBar: widget.estimatesNavigationBar,
      ),
    ));
  }

  Widget _dashboardTaskPills({
    required bool general,
    required int? open,
    required int? started,
  }) {
    Widget pill(
      String label,
      String filter,
      int? count,
      Color ink,
      Color background,
    ) => TextButton(
      style: TextButton.styleFrom(
        foregroundColor: ink,
        backgroundColor: background,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 30),
        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
      onPressed: () => _openDashboardTasks(general: general, status: filter),
      child: Text('${count ?? '—'} $label'),
    );
    return Wrap(
      spacing: 4,
      children: [
        pill(
          'Open',
          'Not Started',
          open,
          const Color(0xFF654300),
          const Color(0xFFF7E5B9),
        ),
        pill(
          'In Progress',
          'In Progress',
          started,
          const Color(0xFF164E83),
          const Color(0xFFD8E8FB),
        ),
      ],
    );
  }

  List<Widget> _ownerDashboardSections() {
    final theme = Theme.of(context);
    final rowStyle = theme.textTheme.titleMedium?.copyWith(
      color: theme.colorScheme.onSurface,
      fontWeight: FontWeight.w700,
    );
    Widget dashboardRow(
      ShopNavigationSection section,
      String title,
      VoidCallback? onTap, {
      int? count,
      IconData? icon,
      Widget? statusActions,
      bool showReviewStatus = false,
      String? subtitle,
    }) {
      final color = widget.navigationColors[section] ?? section.color;
      final label = Text(title, style: rowStyle);
      return ListTile(
        minVerticalPadding: statusActions == null ? null : 4,
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          foregroundColor: color,
          child: Icon(icon ?? section.icon, size: 21),
        ),
        title: statusActions == null
            ? label
            : Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                children: [label, statusActions],
              ),
        subtitle: subtitle == null ? null : Text(subtitle),
        trailing: statusActions != null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showReviewStatus)
                    _DashboardReviewBadge(count: count)
                  else
                    _DashboardCountPill(
                      count: count,
                      accent: color,
                      textStyle: rowStyle,
                    ),
                  const SizedBox(width: 6),
                  SizedBox(
                    width: 18,
                    child: subtitle == null
                        ? null
                        : Icon(Icons.chevron_right, color: color, size: 18),
                  ),
                ],
              ),
        onTap: onTap,
      );
    }

    return [
      BriskersSectionCard(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        title: 'Shop Activity',
        headerGradient: BriskersColors.ownerActivityHeader,
        headerForeground: BriskersColors.text,
        surfaceColor: BriskersColors.ownerActivitySurface,
        headerHeight: 40,
        titleFontSize: 18,
        child: Column(children: [
          dashboardRow(ShopNavigationSection.jobs, 'Active jobs',
            widget.onJobsTap, count: widget.jobsCount),
          const Divider(height: 1, indent: 16, endIndent: 16),
          dashboardRow(ShopNavigationSection.schedule, 'Appointments today',
            widget.onAppointmentsTap, count: widget.appointmentsCount),
          const Divider(height: 1, indent: 16, endIndent: 16),
          dashboardRow(ShopNavigationSection.invoices, 'Open invoices',
            widget.onInvoicesTap, count: widget.invoicesOpenCount),
          if (widget.dashboardTasks case final tasks?)
            ValueListenableBuilder<DashboardTaskCounts?>(
              valueListenable: tasks,
              builder: (_, counts, _) => Column(children: [
                const Divider(height: 1, indent: 16, endIndent: 16),
                dashboardRow(
                  ShopNavigationSection.tasks, 'Service Tasks', null,
                  icon: Icons.assignment_outlined,
                  statusActions: _dashboardTaskPills(
                    general: false, open: counts?.serviceOpen,
                    started: counts?.serviceInProgress,
                  ),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                dashboardRow(
                  ShopNavigationSection.tasks, 'General Tasks', null,
                  icon: Icons.checklist,
                  statusActions: _dashboardTaskPills(
                    general: true, open: counts?.generalOpen,
                    started: counts?.generalInProgress,
                  ),
                ),
              ]),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      BriskersSectionCard(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        title: 'Financial Review',
        action: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: BriskersColors.ownerDashboardLink,
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: _openFinancialQuickView,
          child: const Text('Quick View'),
        ),
        headerGradient: BriskersColors.ownerFinanceHeader,
        headerForeground: BriskersColors.text,
        surfaceColor: BriskersColors.ownerFinanceSurface,
        headerHeight: 40,
        titleFontSize: 18,
        child: Column(children: [
          dashboardRow(
            ShopNavigationSection.reports,
            'Reconcile payments',
            _openPaymentReconciliation,
            count: _paymentsToReview,
            showReviewStatus: true,
            subtitle: 'Payments to review',
            icon: Icons.receipt_long_outlined,
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          dashboardRow(
            ShopNavigationSection.expenses,
            'Review Missing Expenses',
            _openMissingExpenseReview,
            count: _invoicesMissingExpenses,
            showReviewStatus: true,
            subtitle: 'Invoices missing expenses',
            icon: Icons.playlist_add_check,
          ),
        ]),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final owner = widget.roleCode == 'owner';
    final friday = _closeoutFriday;
    if (_showFridayCloseout) {
      return Material(
        child: ShopCloseoutScreen(
          key: ValueKey((widget.businessId, friday)),
          businessId: widget.businessId,
          isOwner: true,
          reports: _closeoutReports,
          refreshToken: widget.attentionRefreshToken,
          bottomNavigationBar: widget.estimatesNavigationBar,
          onBackToDashboard: () => unawaited(_chooseDashboard(regular: true)),
        ),
      );
    }

    return Material(
      color: Colors.white,
      child: SafeArea(
        bottom: false,
        child: NotificationListener<ScrollNotification>(
          onNotification: _onDashboardScroll,
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 158),
              child: Stack(
                children: [
                  Positioned(
                    right: -12,
                    top: 22,
                    width: 230,
                    child: Image.asset(
                      'assets/home_car.png',
                      cacheWidth: (230 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                      opacity: const AlwaysStoppedAnimation<double>(0.20),
                      fit: BoxFit.contain,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 14, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Image.asset(
                              'assets/briskers_header_logo.png',
                              width: 176,
                              fit: BoxFit.contain,
                            ),
                            const Spacer(),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${_greeting()}, Raz',
                          style: TextStyle(
                            color: BriskersPageAccent.of(context),
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          DateFormat('EEEE, MMM d, yyyy').format(now),
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFF667085),
                          ),
                        ),
                        const SizedBox(height: 4),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _loadWeather(forceRefresh: true),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                Icon(
                                  _weatherIcon(_weather?.iconKey ?? 'cloud'),
                                  size: 19,
                                  color: _weather?.iconKey == 'storm'
                                      ? const Color(0xFFC62828)
                                      : const Color(0xFFF4B400),
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    _weather == null
                                        ? (_weatherLoading
                                            ? 'Weather…'
                                            : 'Weather unavailable')
                                        : '${_weather!.temperatureF.round()}° • ${_weather!.condition}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if ((_weather?.message ?? '').isNotEmpty)
                                  Text(
                                    _weather!.message,
                                    style: TextStyle(
                                      color: _weather!.iconKey == 'storm'
                                          ? const Color(0xFFC62828)
                                          : const Color(0xFFE58A00),
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                if (_weatherLoading) ...[
                                  const SizedBox(width: 8),
                                  const SizedBox.square(
                                    dimension: 13,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (owner) ...[
              BriskersSectionCard(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                title: 'Owner Dashboard',
                headerHeight: 46,
                titleFontSize: 20,
                titleMaxLines: 2,
                expanded: false,
                action: _closeoutFriday != null && _regularFriday == _closeoutFriday
                    ? TextButton(
                        onPressed: () => unawaited(_chooseDashboard(regular: false)),
                        style: TextButton.styleFrom(foregroundColor: Colors.white),
                        child: const Text('Friday Closeout'),
                      )
                    : null,
                child: const SizedBox.shrink(),
              ),
              const SizedBox(height: 10),
            ],
            _NeedsAttentionPanel(
              ownerLayout: owner,
              taskCounts: widget.dashboardTasks,
              onOverdueTasks: () => _openDashboardTasks(overdue: true),
              appointmentRequests:
                  _attentionCount('appointment_requests') + widget.websiteAppointmentCount,
              pendingCloseInvoices: owner
                  ? _invoiceCloseoutCount
                  : _attentionCount('pending_close_invoices'),
              unassignedJobs:
                  _attentionCount('unassigned_jobs'),
              unreadMessages:
                  _attentionCount('unread_messages'),
              onAppointmentRequests: widget.websiteAppointmentCount > 0
                  ? widget.onWebsiteAppointmentsTap ?? () => _showAttentionCategory('appointment_requests')
                  : () => _showAttentionCategory('appointment_requests'),
              onPendingCloseInvoices: owner
                  ? _openInvoiceCloseout
                  : () => _showAttentionCategory('pending_close_invoices'),
              onUnassignedJobs: () =>
                  _showAttentionCategory('unassigned_jobs'),
              onUnreadMessages: () =>
                  _showAttentionCategory('unread_messages'),
            ),
            const SizedBox(height: 8),
            if (owner) ...[
              ..._ownerDashboardSections(),
              const SizedBox(height: 12),
              _recentlyViewed(),
              const SizedBox(height: 12),
            ],
            if (!owner || widget.estimatesNavigationBar == null)
              _HomeTiles(
              compactMenu: owner,
              onPayrollTap: OwnerPayrollScreen.enabled && widget.roleCode == 'owner'
                  ? () => _openOwnerSection(ShopNavigationSection.payroll) : null,
              onEmployeesTap: OwnerPayrollScreen.enabled && widget.roleCode == 'owner'
                  ? () => _openOwnerSection(ShopNavigationSection.employees) : null,
              onTasksTap: OwnerPayrollScreen.enabled && widget.roleCode == 'owner'
                  ? () => _openOwnerSection(ShopNavigationSection.tasks) : null,
              onReportsTap: () {
                if (widget.roleCode == 'owner') {
                  _openOwnerSection(ShopNavigationSection.reports);
                } else if (OwnerPayrollScreen.enabled && widget.roleCode == 'mechanic') {
                  Navigator.of(context).push<void>(MaterialPageRoute(
                    builder: (_) => MechanicLaborScreen(
                      businessId: widget.businessId,
                      sharedBottomNavigationBar: widget.estimatesNavigationBar,
                    ),
                  ));
                } else {
                  widget.onMoreTap();
                }
              },
              expandedSection: _expandedSection,
              onToggle: _toggleSection,
              customersDrawer: KeyedSubtree(
                key: _drawerKeys['customers'],
                child: _ActionDrawer(
                color: BriskersColors.customers,
                actions: [
                  _DrawerAction(
                    label: 'View Customers',
                    icon: Icons.people_outline,
                    onTap: widget.onCustomersTap,
                  ),
                  _DrawerAction(
                    label: 'New Customer',
                    icon: Icons.person_add_alt_1,
                    onTap: () async {
                      await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => NewCustomerScreen(
                            businessId: widget.businessId,
                            roleCode: widget.roleCode,
                          ),
                        ),
                      );
                    },
                  ),
                ],
                ),
              ),
              appointmentsDrawer: KeyedSubtree(
                key: _drawerKeys['appointments'],
                child: _ActionDrawer(
                color: BriskersColors.appointments,
                actions: [
                  _DrawerAction(
                    label: 'View Appointments',
                    icon: Icons.calendar_month_outlined,
                    onTap: widget.onAppointmentsTap,
                  ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'New Appointment',
                      icon: Icons.add_circle_outline,
                      onTap: _newAppointment,
                    ),
                ],
                ),
              ),
              estimatesDrawer: KeyedSubtree(
                key: _drawerKeys['estimates'],
                child: _ActionDrawer(
                color: BriskersColors.estimates,
                actions: [
                  _DrawerAction(
                    label: 'View Estimates',
                    icon: Icons.list_alt_outlined,
                    onTap: _viewEstimates,
                  ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'New Estimate',
                      icon: Icons.note_add_outlined,
                      onTap: _createEstimate,
                    ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'Scan from Identifix',
                      icon: Icons.document_scanner_outlined,
                      onTap: _scanIdentifixEstimate,
                    ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'Scan Handwritten Estimate',
                      icon: Icons.edit_note_outlined,
                      onTap: _scanHandwrittenEstimate,
                    ),
                ],
                ),
              ),
              invoicesDrawer: KeyedSubtree(
                key: _drawerKeys['invoices'],
                child: _ActionDrawer(
                color: BriskersColors.invoices,
                actions: [
                  _DrawerAction(
                    label: 'View Invoices',
                    icon: Icons.receipt_long_outlined,
                    onTap: widget.onInvoicesTap,
                  ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'New Invoice',
                      icon: Icons.note_add_outlined,
                      onTap: _createInvoice,
                    ),
                ],
                ),
              ),
              expensesDrawer: KeyedSubtree(
                key: _drawerKeys['expenses'],
                child: _ActionDrawer(
                color: BriskersColors.expenses,
                actions: [
                  _DrawerAction(
                    label: 'View Expenses',
                    icon: Icons.payments_outlined,
                    onTap: _viewExpenses,
                  ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'Scan Expense',
                      icon: Icons.document_scanner_outlined,
                      onTap: () => _newExpense(scan: true),
                    ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'New Expense',
                      icon: Icons.add_card_outlined,
                      onTap: _newExpense,
                    ),
                  if (_canManage)
                    _DrawerAction(
                      label: 'New Quick Expense',
                      icon: Icons.bolt_outlined,
                      onTap: _quickExpense,
                    ),
                ],
                ),
              ),
              onJobsTap: widget.onJobsTap,
              onMoreTap: widget.onMoreTap,
              jobsCount: widget.jobsCount,
              appointmentsCount: widget.appointmentsCount,
              customersNewCount: widget.customersNewCount,
              estimatesOpenCount: widget.estimatesOpenCount,
              invoicesOpenCount: widget.invoicesOpenCount,
            ),
            if (!owner) ...[
              const SizedBox(height: 12),
              _recentlyViewed(),
            ],
            const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashboardCountPill extends StatelessWidget {
  const _DashboardCountPill({
    required this.count,
    required this.accent,
    required this.textStyle,
  });

  final int? count;
  final Color accent;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 38),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(
      count?.toString() ?? '—',
      textAlign: TextAlign.center,
      style: textStyle,
      semanticsLabel: count == null ? 'Count unavailable' : null,
    ),
  );
}

class _DashboardReviewBadge extends StatelessWidget {
  const _DashboardReviewBadge({required this.count});

  final int? count;

  @override
  Widget build(BuildContext context) {
    final clear = count == 0;
    final background = switch (count) {
      0 => Color.alphaBlend(
        BriskersColors.invoices.withValues(alpha: 0.34),
        BriskersColors.surface,
      ),
      null => BriskersColors.divider,
      _ => BriskersColors.destructive,
    };
    return Semantics(
      label: switch (count) {
        0 => 'Nothing to review',
        null => 'Count unavailable',
        1 => '1 item to review',
        _ => '$count items to review',
      },
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('dashboard-review-badge'),
        width: 28,
        height: 28,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(shape: BoxShape.circle, color: background),
        child: clear
            ? const Icon(Icons.check, color: BriskersColors.tabGreen, size: 18)
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  count?.toString() ?? '—',
                  style: TextStyle(
                    color: count == null ? BriskersColors.secondaryText : Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
      ),
    );
  }
}

class _NeedsAttentionPanel extends StatelessWidget {
  const _NeedsAttentionPanel({
    required this.ownerLayout,
    required this.taskCounts,
    required this.onOverdueTasks,
    required this.appointmentRequests,
    required this.pendingCloseInvoices,
    required this.unassignedJobs,
    required this.unreadMessages,
    required this.onAppointmentRequests,
    required this.onPendingCloseInvoices,
    required this.onUnassignedJobs,
    required this.onUnreadMessages,
  });

  final bool ownerLayout;
  final ValueListenable<DashboardTaskCounts?>? taskCounts;
  final VoidCallback onOverdueTasks;
  final int appointmentRequests;
  final int? pendingCloseInvoices;
  final int unassignedJobs;
  final int unreadMessages;
  final VoidCallback onAppointmentRequests;
  final VoidCallback onPendingCloseInvoices;
  final VoidCallback onUnassignedJobs;
  final VoidCallback onUnreadMessages;

  Widget _ownerPanel(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: BriskersColors.text,
    );
    Widget shortcut(
      IconData icon,
      Color accent,
      String label,
      int? count,
      VoidCallback onTap, {
      String? accessibilityLabel,
    }) => InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          child: Row(
            children: [
              Icon(icon, color: accent, size: 19),
              const SizedBox(width: 6),
              Expanded(child: Text(
                label, style: style, semanticsLabel: accessibilityLabel,
              )),
              const SizedBox(width: 4),
              _DashboardReviewBadge(count: count),
            ],
          ),
        ),
      ),
    );

    return BriskersSectionCard(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      title: 'Needs Attention',
      headerGradient: BriskersColors.ownerAttentionHeader,
      headerForeground: BriskersColors.text,
      surfaceColor: BriskersColors.ownerAttentionSurface,
      headerHeight: 40,
      titleFontSize: 18,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Column(children: [
        Table(
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          border: const TableBorder(
            horizontalInside: BorderSide(color: BriskersColors.divider),
            verticalInside: BorderSide(color: BriskersColors.divider),
          ),
          children: [
            TableRow(children: [
              shortcut(Icons.calendar_month_outlined, BriskersColors.appointments,
                'Requests', appointmentRequests, onAppointmentRequests,
                accessibilityLabel: 'Appointment Requests'),
              shortcut(Icons.receipt_long_outlined, BriskersColors.invoices,
                'Invoice Closeout', pendingCloseInvoices, onPendingCloseInvoices),
            ]),
            TableRow(children: [
              shortcut(Icons.build_outlined, BriskersColors.jobs,
                'Unassigned jobs', unassignedJobs, onUnassignedJobs),
              shortcut(Icons.chat_bubble_outline, BriskersColors.reports,
                'Unread messages', unreadMessages, onUnreadMessages),
            ]),
          ],
        ),
        if (taskCounts case final counts?)
          ValueListenableBuilder<DashboardTaskCounts?>(
            valueListenable: counts,
            builder: (_, value, _) {
              final overdue = value?.overdue ?? 0;
              return overdue == 0 ? const SizedBox.shrink() : Column(children: [
                const Divider(height: 1),
                shortcut(Icons.schedule_outlined, BriskersColors.destructive,
                  'Overdue tasks', overdue, onOverdueTasks),
              ]);
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (ownerLayout) return _ownerPanel(context);

    Widget item(
      IconData icon,
      int count,
      String label,
      VoidCallback onTap,
    ) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                children: [
                  Icon(
                    icon,
                    size: 24,
                    color: count > 0
                        ? const Color(0xFFC62828)
                        : const Color(0xFF344054),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: count > 0
                          ? const Color(0xFFC62828)
                          : const Color(0xFF101828),
                    ),
                  ),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF475467),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F7FB),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          const Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Needs Attention',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              item(
                Icons.calendar_month_outlined,
                appointmentRequests,
                'Appointment\nRequests',
                onAppointmentRequests,
              ),
              const SizedBox(
                height: 58,
                child: VerticalDivider(width: 1),
              ),
              item(
                Icons.receipt_long_outlined,
                pendingCloseInvoices ?? 0,
                'Ready to\nClose',
                onPendingCloseInvoices,
              ),
              const SizedBox(
                height: 58,
                child: VerticalDivider(width: 1),
              ),
              item(
                Icons.build_outlined,
                unassignedJobs,
                'Unassigned\nJobs',
                onUnassignedJobs,
              ),
              const SizedBox(
                height: 58,
                child: VerticalDivider(width: 1),
              ),
              item(
                Icons.chat_bubble_outline,
                unreadMessages,
                'Unread\nMessages',
                onUnreadMessages,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HomeTiles extends StatelessWidget {
  const _HomeTiles({
    required this.compactMenu,
    required this.expandedSection,
    required this.onToggle,
    required this.customersDrawer,
    required this.appointmentsDrawer,
    required this.estimatesDrawer,
    required this.invoicesDrawer,
    required this.expensesDrawer,
    required this.onJobsTap,
    required this.onMoreTap,
    required this.onReportsTap,
    this.onTasksTap,
    this.onPayrollTap,
    this.onEmployeesTap,
    required this.jobsCount,
    required this.appointmentsCount,
    required this.customersNewCount,
    required this.estimatesOpenCount,
    required this.invoicesOpenCount,
  });

  final bool compactMenu;
  final String? expandedSection;
  final ValueChanged<String> onToggle;
  final Widget customersDrawer;
  final Widget appointmentsDrawer;
  final Widget estimatesDrawer;
  final Widget invoicesDrawer;
  final Widget expensesDrawer;
  final VoidCallback onJobsTap;
  final VoidCallback onMoreTap;
  final VoidCallback onReportsTap;
  final VoidCallback? onTasksTap;
  final VoidCallback? onPayrollTap,onEmployeesTap;
  final int jobsCount;
  final int appointmentsCount;
  final int customersNewCount;
  final int estimatesOpenCount;
  final int invoicesOpenCount;

  Widget _tile(
    String label,
    String subtitle,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) {
    if (compactMenu) {
      return ListTile(
        dense: true,
        leading: Icon(icon, color: color),
        title: Text(label),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        height: 71,
        padding: const EdgeInsets.fromLTRB(12, 6, 9, 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.11),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: Color(0xFF101828),
              ),
            ),
            const Spacer(),
            Row(
              children: [
                Icon(icon, color: color, size: 28),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF667085),
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, color: color, size: 23),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget row(Widget left, Widget right) => compactMenu
        ? Column(children: [left, right])
        : Row(
          children: [
            Expanded(child: left),
            const SizedBox(width: 10),
            Expanded(child: right),
          ],
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: [
          if (compactMenu)
            const ListTile(title: Text('Menu', style: TextStyle(fontWeight: FontWeight.w800))),
          row(
            _tile(
              'Customers',
              '$customersNewCount New',
              Icons.people_outline,
              BriskersColors.customers,
              () => onToggle('customers'),
            ),
            _tile(
              'Appointments',
              '$appointmentsCount Today',
              Icons.calendar_month_outlined,
              BriskersColors.appointments,
              () => onToggle('appointments'),
            ),
          ),
          if (expandedSection == 'customers' ||
              expandedSection == 'appointments') ...[
            const SizedBox(height: 5),
            expandedSection == 'customers'
                ? customersDrawer
                : appointmentsDrawer,
          ],
          const SizedBox(height: 5),
          row(
            _tile(
              'Estimates',
              '$estimatesOpenCount Open',
              Icons.request_quote_outlined,
              BriskersColors.estimates,
              () => onToggle('estimates'),
            ),
            _tile(
              'Invoices',
              '$invoicesOpenCount Open',
              Icons.receipt_long_outlined,
              BriskersColors.invoices,
              () => onToggle('invoices'),
            ),
          ),
          if (expandedSection == 'estimates' ||
              expandedSection == 'invoices') ...[
            const SizedBox(height: 5),
            expandedSection == 'estimates'
                ? estimatesDrawer
                : invoicesDrawer,
          ],
          const SizedBox(height: 5),
          row(
            _tile(
              'Jobs',
              '$jobsCount Active',
              Icons.build_outlined,
              BriskersColors.jobs,
              onJobsTap,
            ),
            _tile(
              'Expenses',
              '0 Today',
              Icons.payments_outlined,
              BriskersColors.expenses,
              () => onToggle('expenses'),
            ),
          ),
          if (expandedSection == 'expenses') ...[
            const SizedBox(height: 5),
            expensesDrawer,
          ],
          const SizedBox(height: 5),
          if (onTasksTap != null) ...[
            _tile('Tasks', 'Service & General Tasks', Icons.assignment_outlined,
              BriskersColors.jobs, onTasksTap!),
            const SizedBox(height: 5),
          ],
          if(onPayrollTap!=null && onEmployeesTap!=null) ...[
            row(
              _tile('Payroll','Weekly labor & balances',Icons.account_balance_wallet_outlined,BriskersColors.invoices,onPayrollTap!),
              _tile('Employees','Profiles & details',Icons.badge_outlined,BriskersColors.estimates,onEmployeesTap!),
            ),
            const SizedBox(height:5),
          ],
          row(
            _tile(
              'Reports',
              'View Reports',
              Icons.bar_chart_outlined,
              BriskersColors.reports,
              onReportsTap,
            ),
            _tile(
              'Chat',
              '0 Unread',
              Icons.chat_bubble_outline,
              BriskersColors.chat,
              onMoreTap,
            ),
          ),
        ],
      ),
    );
  }
}

class _DrawerAction {
  const _DrawerAction({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
}

class _ActionDrawer extends StatelessWidget {
  const _ActionDrawer({
    required this.color,
    required this.actions,
  });

  final Color color;
  final List<_DrawerAction> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var index = 0; index < actions.length; index++) ...[
            ListTile(
              dense: true,
              minVerticalPadding: 8,
              leading: Icon(actions[index].icon, color: color),
              title: Text(
                actions[index].label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              trailing: const Icon(Icons.chevron_right, size: 22),
              onTap: actions[index].onTap,
            ),
            if (index < actions.length - 1)
              Divider(
                height: 1,
                indent: 52,
                color: color.withValues(alpha: 0.22),
              ),
          ],
        ],
      ),
    );
  }
}

