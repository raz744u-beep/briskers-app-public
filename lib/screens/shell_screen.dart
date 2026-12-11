import 'reports/owner_reports_screen.dart';
import '../services/verified_invoice_close_events.dart';
import '../services/local_warranty_companies.dart';
import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/briskers_colors.dart';
import '../core/supabase_config.dart';
import '../core/connection_mode.dart';
import '../core/briskers_i18n.dart';
import '../core/employee_role_style.dart';
import '../core/navigation_content_timing.dart';
import '../services/customer_vehicle_sync_service.dart';
import '../services/expenseiq_background_scheduler.dart';
import '../services/customer_notification_service.dart';
import '../services/document_index_sync_service.dart';
import '../services/appointment_sync_service.dart';
import '../services/job_sync_service.dart';
import '../services/owner_job_retirement_service.dart';
import '../services/local_appointment_repository.dart';
import '../services/local_customer_repository.dart';
import '../services/local_document_repository.dart';
import '../services/briskers_api.dart';
import '../services/local_payment_methods_cache.dart';
import '../services/local_standard_notes_service.dart';
import '../services/local_job_repository.dart';
import '../services/local_payroll_repository.dart';
import '../local/local_database_provider.dart';
import '../services/website_appointment_alerts.dart';
import '../services/website_appointment_inbox.dart';
import '../widgets/briskers_page_header.dart';
import '../widgets/connection_header_toggle.dart';
import '../widgets/briskers_module_dock.dart';
import '../widgets/stale_keyboard_inset_guard.dart';
import '../widgets/retained_module_stack.dart';
import '../widgets/website_request_banner.dart';
import 'expenses_screen.dart';
import 'appointments_screen.dart';
import 'appointments/website_appointment_inbox_screen.dart';
import 'customers/customers_screen.dart';
import 'customers/new_customers_screen.dart';
import 'home_screen.dart';
import 'jobs_screen.dart';
import 'more_screen.dart';
import 'documents_screen.dart';
import 'payroll/owner_payroll_screen.dart';
import 'settings/employees_settings_screen.dart';
import 'settings/navigation_settings_screen.dart';
import 'settings/settings_screen.dart';

class ShellScreen extends StatefulWidget {
  const ShellScreen({
    super.key,
    required this.businessId,
    required this.businessName,
    required this.roleCode,
    this.initialIndex = 0,
  });

  final String businessId;
  final String businessName;
  final String roleCode;
  final int initialIndex;

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> with WidgetsBindingObserver {
  static const _api = BriskersApi();
  bool _preparingOfflineChoices = false;
  bool _retirementSyncing = false;
  bool _foreground = true;
  Timer? _retirementRetry;
  StreamSubscription<String>? _retirementChanges;
  static const _sectionColors = [
    BriskersColors.today,
    BriskersColors.customersPage,
    BriskersColors.jobs,
    BriskersColors.estimates,
    BriskersColors.invoices,
    BriskersColors.schedule,
    BriskersColors.expenses,
    BriskersColors.more,
  ];

  int _index = 0;
  List<ShopNavigationItem> _navigation = ShopNavigationPreferences.defaults;

  final _navigationColors =
      ValueNotifier<Map<ShopNavigationSection, Color>>(const {});

  Widget _pageAccent(ShopNavigationSection section, Widget child) =>
      ValueListenableBuilder(
        valueListenable: _navigationColors,
        child: child,
        builder: (_, colors, child) =>
            BriskersPageAccent(color: colors[section], child: child!),
      );

  void _navigationChanged() {
    if (ShopNavigationPreferences.changes.value == widget.businessId) {
      unawaited(_loadNavigation());
    }
  }

  Future<void> _loadNavigation() async {
    if (widget.roleCode != 'owner') return;
    final business = widget.businessId;
    try {
      final preferences = ShopNavigationPreferences(business);
      final items = await preferences.load();
      final colors = await preferences.loadColors();
      if (mounted && widget.businessId == business && widget.roleCode == 'owner') {
        setState(() => _navigation = items);
        _navigationColors.value = colors;
      }
    } catch (_) {
      // The default dock always provides access to Settings.
    }
  }

  int _customersRefreshToken = 0;
  int _customerNavigationRequest = 0;
  List<String>? _focusedCustomerIds;
  CustomerNotificationService? _customerNotifications;
  StreamSubscription<String>? _customerReviewsSubscription;
  int _jobsRefreshToken = 0;
  int _estimatesDockReset = 0;
  int _invoicesDockReset = 0;
  int _scheduleDockReset = 0;
  DateTime? _bookedScheduleDay;
  int _expensesDockReset = 0;
  int _homeAttentionRefreshToken = 0;
  int _homeEntryToken = 0;
  Map<String, dynamic> _navCounts = const {
    'customers': 0,
    'appointments': 0,
    'jobs': 0,
  };
  late String _businessName;
  final Map<int, Widget> _lazyPages = {};
  final LocalJobRepository _localJobs = LocalJobRepository();
  final LocalAppointmentRepository _localAppointments =
      LocalAppointmentRepository();
  final LocalCustomerRepository _localCustomers = LocalCustomerRepository();
  final LocalDocumentRepository _localDocuments = LocalDocumentRepository();
  final _dashboardTasks = ValueNotifier<DashboardTaskCounts?>(null);
  StreamSubscription<DashboardTaskCounts>? _tasksCountSubscription;
  int _homeJobsCount = 0;
  int _homeAppointmentsCount = 0;
  int _homeCustomersNewCount = 0;
  int _homeEstimatesOpenCount = 0;
  int _homeInvoicesOpenCount = 0;
  StreamSubscription<int>? _homeJobsCountSubscription;
  StreamSubscription<String>? _homeJobsSyncSubscription;
  StreamSubscription<int>? _homeAppointmentsCountSubscription;
  StreamSubscription<String>? _homeAppointmentsSyncSubscription;
  StreamSubscription<int>? _homeCustomersTableSubscription;
  StreamSubscription<String>? _homeCustomersSyncSubscription;
  StreamSubscription<int>? _homeEstimatesCountSubscription;
  StreamSubscription<int>? _homeInvoicesCountSubscription;
  StreamSubscription<VerifiedInvoiceClosed>? _invoiceClosures;
  StreamSubscription<String>? _homeDocumentsSyncSubscription;
  final List<StreamSubscription<dynamic>> _websiteAlertSubscriptions = [];
  Timer? _websiteRequestTimer;
  VoidCallback? _websiteBannerAction;
  Future<void> Function()? _checkWebsiteRequests;
  VoidCallback? _openWebsiteRequests;
  int _websiteAppointmentCount = 0;

  void _setWebsiteAppointmentCount(int count) {
    if (mounted && count != _websiteAppointmentCount) {
      setState(() => _websiteAppointmentCount = count);
    }
  }

  Future<void> _startWebsiteAlerts() async {
    if (!{'owner', 'manager', 'office'}.contains(widget.roleCode)) return;
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return;
    final alerts = WebsiteAppointmentAlerts(widget.businessId, userId);
    final appointmentSync = AppointmentSyncService();
    final inbox = WebsiteAppointmentInbox(businessId: widget.businessId, userId: userId);
    final bannerKey = 'website_request_banner_seen_${inbox.businessId}_$userId';

    var openingWebsiteInbox = false;
    Future<void> openInbox({String? requestId}) async {
      if (!await inbox.isEnabled() || !mounted || supabase.auth.currentUser?.id != userId) {
        return;
      }
      if (identical(WebsiteRequestBanner.action.value, _websiteBannerAction)) {
        WebsiteRequestBanner.action.value = null;
      }
      if (openingWebsiteInbox || WebsiteAppointmentInboxScreen.isOpen) return;
      openingWebsiteInbox = true;
      try {
        await Navigator.of(context, rootNavigator: true).push(
          MaterialPageRoute<void>(
            builder: (_) => WebsiteAppointmentInboxScreen(
              roleCode: widget.roleCode,
              sharedBottomNavigationBar: _shellNavigationBar(nested: true),
              inbox: inbox,
              requestId: requestId,
              onBooked: () async => _checkWebsiteRequests?.call(),
              onRemoved: () => unawaited(_checkWebsiteRequests?.call() ?? Future.value()),
              onViewSchedule: _openBookedSchedule,
            ),
          ),
        );
      } finally {
        openingWebsiteInbox = false;
        if (mounted) unawaited(_checkWebsiteRequests?.call() ?? Future.value());
      }
    }

    _openWebsiteRequests = () => unawaited(openInbox());

    Future<void> refresh([String? token]) async {
      try {
        await alerts.refreshRegistration(token);
      } catch (_) {
        // A later token refresh or app launch retries registration.
      }
    }

    var checkingWebsiteRequests = false;
    _checkWebsiteRequests = () async {
      if (!mounted || !_foreground || checkingWebsiteRequests) return;
      checkingWebsiteRequests = true;
      try {
        if (!await inbox.isEnabled()) {
          _setWebsiteAppointmentCount(0);
          await alerts.updateEstimateBadge(0);
          return;
        }
        final requests = await inbox.refresh();
        if (!mounted || !_foreground ||
            widget.businessId != inbox.businessId ||
            supabase.auth.currentUser?.id != userId) {
          return;
        }
        final booked = await appointmentSync.websiteBookings(inbox.businessId)
            .timeout(const Duration(seconds: 5));
        if (!mounted || widget.businessId != inbox.businessId ||
            supabase.auth.currentUser?.id != userId) {
          return;
        }
        final pending = requests.where((request) =>
            !booked.contains(request.bookingOperationId));
        _setWebsiteAppointmentCount(pending.where((request) => !request.isEstimate).length);
        final alertsEnabled = await alerts.isEnabled();
        try {
          await alerts.updateEstimateBadge(
            alertsEnabled ? pending.where((request) => request.isEstimate).length : 0,
          );
        } catch (_) {
          // In-app banners remain available if Android cannot post the badge.
        }
        if (!alertsEnabled) return;
        final preferences = await SharedPreferences.getInstance();
        final lastSeen = preferences.getInt(bannerKey) ?? 0;
        final shownKey = '${bannerKey}_request_ids';
        final shown = preferences.getStringList(shownKey)?.toSet() ?? <String>{};
        final next = requests.reversed.where((request) {
          final operationId = request.bookingOperationId;
          return operationId != null && !booked.contains(operationId) &&
              request.receivedAt.millisecondsSinceEpoch > lastSeen &&
              !shown.contains(request.id);
        }).firstOrNull;
        if (next == null || !mounted || !_foreground ||
            openingWebsiteInbox || WebsiteAppointmentInboxScreen.isOpen ||
            WebsiteRequestBanner.action.value != null ||
            widget.businessId != inbox.businessId ||
            supabase.auth.currentUser?.id != userId) {
          return;
        }
        _websiteBannerAction = () => unawaited(openInbox(requestId: next.id));
        WebsiteRequestBanner.titleKey = next.isEstimate
            ? 'websiteAlertEstimate'
            : 'websiteAlertAppointment';
        WebsiteRequestBanner.onDismiss = () => unawaited(_checkWebsiteRequests!());
        WebsiteRequestBanner.action.value = _websiteBannerAction;
        shown.add(next.id);
        await preferences.setStringList(shownKey, [
          for (final request in requests)
            if (shown.contains(request.id)) request.id,
        ]);
      } catch (_) {
        // The next foreground check can retry.
      } finally {
        checkingWebsiteRequests = false;
      }
    };
    _websiteRequestTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(_checkWebsiteRequests!());
    });
    unawaited(_checkWebsiteRequests!());

    if (!await WebsiteAppointmentAlerts.available() || !mounted) return;
    _websiteAlertSubscriptions.addAll([
      FirebaseMessaging.instance.onTokenRefresh.listen(refresh),
      FirebaseMessaging.onMessageOpenedApp.listen((message) {
        if (alerts.matches(message)) unawaited(openInbox());
      }),
      FirebaseMessaging.onMessage.listen((message) {
        if (alerts.matches(message)) unawaited(_checkWebsiteRequests!());
      }),
    ]);
    try {
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null && alerts.matches(initial)) await openInbox();
    } catch (_) {
      // Existing app navigation is available when Firebase is unavailable.
    }
    unawaited(refresh());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ShopNavigationPreferences.changes.addListener(_navigationChanged);
    unawaited(_loadNavigation());
    // Schedule after the first frame: registration must never hold startup,
    // list navigation, database edits, or initial record paint.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ExpenseIqBackgroundScheduler
          .scheduleOfflineMediaMirror(widget.businessId)
          .catchError((Object _) {}));
    });
    _retirementRetry = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_foreground) unawaited(_syncRetirements());
    });
    _retirementChanges = OwnerJobRetirementService.statusEvents.listen((businessId) {
      if (mounted && businessId == widget.businessId) {
        _refreshHomeJobsCount();
        _refreshHomeEstimatesCount();
        _refreshHomeInvoicesCount();
      }
    });
    unawaited(_syncRetirements());
    final userId = supabase.auth.currentUser?.id;
    if (userId != null) {
      _customerNotifications = CustomerNotificationService(
        businessId: widget.businessId, userId: userId);
    }
    _customerReviewsSubscription = CustomerNotificationService.changes.listen((businessId) {
      if (businessId == widget.businessId) _refreshHomeCustomersCount();
    });
    unawaited(_startWebsiteAlerts());
    _businessName = widget.businessName;
    _index = widget.initialIndex.clamp(0, 7);
    BriskersConnectionModeController.instance.addListener(_connectionChanged);
    unawaited(_prepareOfflineChoices());
    _watchTasksCount();
    _refreshHomeJobsCount();
    _homeJobsCountSubscription = _localJobs
        .watchActiveJobCount(widget.businessId)
        .listen((count) {
          _applyHomeJobsCount(count);
          if (mounted) {
            setState(() => _homeAttentionRefreshToken++);
          }
        });
    _homeJobsSyncSubscription = JobSyncService.syncEvents.listen((businessId) {
      if (businessId == widget.businessId) {
        _refreshHomeJobsCount();
      }
    });
    _refreshHomeAppointmentsCount();
    _homeAppointmentsCountSubscription = _localAppointments
        .watchConfirmedTodayCount(widget.businessId)
        .listen(_applyHomeAppointmentsCount);
    _homeAppointmentsSyncSubscription =
        AppointmentSyncService.syncEvents.listen((businessId) {
      if (businessId == widget.businessId) {
        _refreshHomeAppointmentsCount();
      }
    });
    _refreshHomeCustomersCount();
    _homeCustomersTableSubscription =
        _localCustomers.watchCustomerTotal(widget.businessId).listen((_) {
      _refreshHomeCustomersCount();
    });
    _homeCustomersSyncSubscription =
        CustomerVehicleSyncService.syncEvents.listen((businessId) {
      if (businessId == widget.businessId) {
        _refreshHomeCustomersCount();
      }
    });
    _refreshHomeEstimatesCount();
    _homeEstimatesCountSubscription = _localDocuments
        .watchOpenEstimateCount(widget.businessId)
        .listen(_applyHomeEstimatesCount);
    _invoiceClosures = VerifiedInvoiceCloseEvents.changes.listen((event) {
      if (!mounted || event.businessId != widget.businessId) return;
      _refreshHomeInvoicesCount();
      setState(() => _homeAttentionRefreshToken++);
    });
    _homeInvoicesCountSubscription = _localDocuments
        .watchOpenInvoiceCount(widget.businessId)
        .listen(_applyHomeInvoicesCount);
    _homeDocumentsSyncSubscription =
        DocumentIndexSyncService.syncEvents.listen((businessId) {
      if (businessId == widget.businessId) {
        _refreshHomeEstimatesCount();
        _refreshHomeInvoicesCount();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _refreshHomeCustomersCount();
      unawaited(_syncRetirements());
      final checkWebsiteRequests = _checkWebsiteRequests;
      if (checkWebsiteRequests != null) unawaited(checkWebsiteRequests());
    }
  }

  void _connectionChanged() {
    if (!mounted) return;
    unawaited(_prepareOfflineChoices());
    unawaited(_syncRetirements());
    _refreshHomeCustomersCount();
    setState(() {
      _lazyPages.clear();
      _customersRefreshToken++;
      _jobsRefreshToken++;
    });
  }

  Future<void> _syncRetirements() async {
    if (!OwnerJobRetirementService.isTombstoneReaderRole(widget.roleCode) ||
        !mounted || !_foreground || _retirementSyncing ||
        BriskersConnectionModeController.instance.forceOffline) {
      return;
    }
    final businessId = widget.businessId;
    final actorId = supabase.auth.currentUser?.id;
    if (actorId == null) return;
    _retirementSyncing = true;
    try {
      final service = OwnerJobRetirementService();
      await service.pullTombstones(businessId);
      if (!mounted || !_foreground || widget.businessId != businessId ||
          BriskersConnectionModeController.instance.forceOffline ||
          supabase.auth.currentUser?.id != actorId) {
        return;
      }
      await service.flush(businessId,
        actorId: actorId, isOwner: widget.roleCode == 'owner');
    } catch (_) {
      // The persisted sync diagnostics explain any block; uncertainty never
      // clears a fence. Foreground retries and app restart resume the request.
    } finally {
      _retirementSyncing = false;
    }
  }

  /// Preload the shop's actual payment method IDs for future offline use.
  /// Never invent method IDs or block app navigation on connectivity.
  Future<void> _prepareOfflineChoices() async {
    if (_preparingOfflineChoices ||
        BriskersConnectionModeController.instance.forceOffline) {
      return;
    }
    _preparingOfflineChoices = true;
    try {
      final options = await _api.paymentOptions(widget.businessId);
      final methods = List<dynamic>.from(options['methods'] ?? const [])
          .whereType<Map>()
          .map((value) => Map<String, dynamic>.from(value))
          .toList();
      if (methods.isNotEmpty) {
        await const LocalPaymentMethodsCache().save(widget.businessId, methods);
      }
    } catch (_) {
      // An unavailable network must not prevent local app use.
    }
    try {
      // Warranty company choice should be available in the same form offline.
      // IDs come from actual shop configuration, never fabricated defaults.
      await LocalWarrantyCompanies().available(widget.businessId);
    } catch (_) {
      // Retain the last known shop-scoped warranty company list.
    }
    try {
      await LocalStandardNotesService().available(
        widget.businessId, offline: false);
    } catch (_) {
      // Unsynced templates remain saved and retry when online again.
    } finally {
      _preparingOfflineChoices = false;
    }
  }

  void _applyHomeJobsCount(int count) {
    if (!mounted) return;
    final navCount =
        int.tryParse(_navCounts['jobs']?.toString() ?? '') ?? 0;
    if (count == _homeJobsCount && count == navCount) return;
    setState(() {
      _homeJobsCount = count;
      _navCounts = Map<String, dynamic>.from(_navCounts)
        ..['jobs'] = count;
    });
  }

  Future<void> _refreshHomeJobsCount() async {
    try {
      final count = await _localJobs.activeJobCount(widget.businessId);
      _applyHomeJobsCount(count);
    } catch (_) {}
  }

  void _applyHomeAppointmentsCount(int count) {
    if (!mounted) return;
    final navCount =
        int.tryParse(_navCounts['appointments']?.toString() ?? '') ?? 0;
    if (count == _homeAppointmentsCount && count == navCount) return;
    setState(() {
      _homeAppointmentsCount = count;
      _navCounts = Map<String, dynamic>.from(_navCounts)
        ..['appointments'] = count;
    });
  }

  Future<void> _refreshHomeAppointmentsCount() async {
    try {
      final count =
          await _localAppointments.confirmedTodayCount(widget.businessId);
      _applyHomeAppointmentsCount(count);
    } catch (_) {}
  }

  void _applyHomeCustomersCount(int count) {
    if (!mounted) return;
    final navCount =
        int.tryParse(_navCounts['customers']?.toString() ?? '') ?? 0;
    if (count == _homeCustomersNewCount && count == navCount) return;
    setState(() {
      _homeCustomersNewCount = count;
      _navCounts = Map<String, dynamic>.from(_navCounts)
        ..['customers'] = count;
    });
  }

  Future<void> _refreshHomeCustomersCount() async {
    try {
      final ids = await _customerNotifications?.unreadCustomerIds() ?? const <String>[];
      final count = ids.length;
      _applyHomeCustomersCount(count);
    } catch (_) {}
  }

  void _applyHomeEstimatesCount(int count) {
    if (!mounted || count == _homeEstimatesOpenCount) return;
    setState(() => _homeEstimatesOpenCount = count);
  }

  Future<void> _refreshHomeEstimatesCount() async {
    try {
      final count = await _localDocuments.openEstimateCount(widget.businessId);
      _applyHomeEstimatesCount(count);
    } catch (_) {}
  }

  void _applyHomeInvoicesCount(int count) {
    if (!mounted || count == _homeInvoicesOpenCount) return;
    setState(() => _homeInvoicesOpenCount = count);
  }

  Future<void> _refreshHomeInvoicesCount() async {
    try {
      final count = await _localDocuments.openInvoiceCount(widget.businessId);
      _applyHomeInvoicesCount(count);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant ShellScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId ||
        oldWidget.roleCode != widget.roleCode) {
      _tasksCountSubscription?.cancel();
      _tasksCountSubscription = null;
      _dashboardTasks.value = null;
      _watchTasksCount();
    }
  }

  void _watchTasksCount() {
    if (widget.roleCode != 'owner' || !OwnerPayrollScreen.enabled) return;
    _tasksCountSubscription = LocalPayrollRepository(
      localDatabase,
      business: widget.businessId,
      owner: true,
    ).watchDashboardTaskCounts().listen(
      (count) {
        if (mounted) _dashboardTasks.value = count;
      },
      onError: (Object error) {
        // Keep the last saved count while local storage is temporarily busy.
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ShopNavigationPreferences.changes.removeListener(_navigationChanged);
    _tasksCountSubscription?.cancel();
    _dashboardTasks.dispose();
    _navigationColors.dispose();
    _retirementRetry?.cancel();
    _websiteRequestTimer?.cancel();
    _retirementChanges?.cancel();
    _customerReviewsSubscription?.cancel();
    final bannerAction = _websiteBannerAction;
    if (bannerAction != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(WebsiteRequestBanner.action.value, bannerAction)) {
          WebsiteRequestBanner.action.value = null;
          WebsiteRequestBanner.onDismiss = null;
        }
      });
    }
    for (final subscription in _websiteAlertSubscriptions) {
      unawaited(subscription.cancel());
    }
    BriskersConnectionModeController.instance.removeListener(_connectionChanged);
    _homeJobsCountSubscription?.cancel();
    _homeJobsSyncSubscription?.cancel();
    _homeAppointmentsCountSubscription?.cancel();
    _homeAppointmentsSyncSubscription?.cancel();
    _homeCustomersTableSubscription?.cancel();
    _homeCustomersSyncSubscription?.cancel();
    _homeEstimatesCountSubscription?.cancel();
    _homeInvoicesCountSubscription?.cancel();
    _invoiceClosures?.cancel();
    _homeDocumentsSyncSubscription?.cancel();
    super.dispose();
  }

  Future<void> _openCustomers(int request) async {
    List<String> ids;
    try {
      ids = await _customerNotifications?.unreadCustomerIds() ?? const <String>[];
    } catch (_) {
      // A read failure must not consume the inbox or pretend the badge is zero.
      if (!mounted || request != _customerNavigationRequest) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('newCustomersLoadError'))));
      return;
    }
    if (!mounted || request != _customerNavigationRequest) return;
    setState(() {
      _focusedCustomerIds = ids.isEmpty ? null : List.unmodifiable(ids);
      _index = 1;
      _customersRefreshToken++;
    });
    _applyHomeCustomersCount(ids.length);
  }

  Future<void> _reviewCustomer(String id) async {
    try {
      await _customerNotifications?.markReviewed([id]);
    } catch (_) {
      // Retain the badge on storage failure; never optimistically clear it.
    }
  }

  void _viewAllCustomers() {
    _customerNavigationRequest++;
    setState(() {
      _focusedCustomerIds = null;
      _index = 1;
      _customersRefreshToken++;
    });
  }

  void _selectCustomersFromDock() {
    // The Customers badge represents unread customer arrivals, not the
    // total customer count. A normal-sized tab tap must show those people,
    // not require a precision tap on the tiny badge label.
    // Do not consume events here; only explicit review marks them read.
    if (_homeCustomersNewCount > 0 && _customerNotifications != null) {
      // Navigate immediately, even when SQLite notification reads are busy
      // with a large customer bootstrap. Replace with the review queue when
      // its exact IDs are available; never consume unread events on tap.
      _goTo(1);
      final request = ++_customerNavigationRequest;
      unawaited(_openCustomers(request));
      return;
    }
    _goTo(1);
  }

  void _goTo(int index) {
    FocusManager.instance.primaryFocus?.unfocus();
    final timedModule = switch (index) {
      3 => 'estimates',
      4 => 'invoices',
      5 => 'appointments',
      _ => null,
    };
    if (timedModule != null) {
      NavigationContentTiming.start(timedModule);
    } else {
      NavigationContentTiming.cancel();
    }
    // General navigation (Home shortcuts and View all) stays unfiltered;
    // the dock Customers destination routes through _selectCustomersFromDock.
    ++_customerNavigationRequest;
    setState(() {
      _index = index;
      if (index == 1) {
        _focusedCustomerIds = null;
        _customersRefreshToken++;
      }
      if (index == 2) _jobsRefreshToken++;
      if (index == 3) _estimatesDockReset++;
      if (index == 4) _invoicesDockReset++;
      if (index == 5) {
        _bookedScheduleDay = null;
        _scheduleDockReset++;
      }
      if (index == 6) _expensesDockReset++;
      if (index == 0) _homeEntryToken++;
    });
  }

  String get _roleLabel => roleLabel(widget.roleCode);

  void _openBookedSchedule(DateTime day) {
    _goTo(5);
    setState(() => _bookedScheduleDay = day);
  }

  Widget _shellNavigationBar({bool nested = false, ShopNavigationSection? selected}) {
    final owner = widget.roleCode == 'owner';
    final sections = [
      for (final item in (owner ? _navigation : ShopNavigationPreferences.defaults))
        if (item.visible && (item.section.index < 8 ||
            item.section == ShopNavigationSection.settings ||
            (owner && OwnerPayrollScreen.enabled)))
          item.section,
    ];
    final counts = {
      ShopNavigationSection.customers: _homeCustomersNewCount,
      ShopNavigationSection.jobs: _homeJobsCount,
      ShopNavigationSection.estimates: _homeEstimatesOpenCount,
      ShopNavigationSection.invoices: _homeInvoicesOpenCount,
      ShopNavigationSection.schedule: _homeAppointmentsCount,
    };
    Widget dock(int tasksCount) => ValueListenableBuilder(
      valueListenable: _navigationColors,
      builder: (_, colors, _) => BriskersModuleDock(
        selectedIndex: sections.indexOf(selected ?? ShopNavigationSection.values[_index]),
        destinations: [
          for (final section in sections)
            BriskersDockDestination(
              label: section.label, icon: section.icon, color: colors[section] ?? section.color,
              count: section == ShopNavigationSection.tasks
                  ? tasksCount
                  : counts[section] ?? 0,
            ),
        ],
        onBadgeSelected: (position) {
          final section = sections[position];
          if (section != ShopNavigationSection.customers) {
            _selectDockSection(section, nested: nested);
            return;
          }
          if (nested) _returnToShell();
          _goTo(1);
          final request = ++_customerNavigationRequest;
          unawaited(_openCustomers(request));
        },
        onSelected: (position) => _selectDockSection(sections[position], nested: nested),
      ),
    );
    if (!sections.contains(ShopNavigationSection.tasks)) return dock(0);
    return ValueListenableBuilder<DashboardTaskCounts?>(
      valueListenable: _dashboardTasks,
      builder: (_, count, _) => dock(count == null ? 0
          : count.serviceOpen + count.serviceInProgress +
              count.generalOpen + count.generalInProgress),
    );
  }

  void _returnToShell() {
    final shellRoute = ModalRoute.of(context);
    Navigator.of(context).popUntil((route) => route == shellRoute || route.isFirst);
  }

  void _selectDockSection(ShopNavigationSection section, {required bool nested}) {
    if (nested) _returnToShell();
    if (section == ShopNavigationSection.customers) {
      _selectCustomersFromDock();
      return;
    }
    if (section.index < 8) {
      _goTo(section.index);
      return;
    }
    final dock = _shellNavigationBar(nested: true, selected: section);
    final Widget page;
    if (section == ShopNavigationSection.settings) {
      page = SettingsScreen(
        sharedBottomNavigationBar: dock,
        businessId: widget.businessId,
        businessName: _businessName,
        roleCode: widget.roleCode,
        onBusinessNameChanged: (name) => setState(() => _businessName = name),
      );
    } else if (section == ShopNavigationSection.reports) {
      if (widget.roleCode != 'owner') return;
      page = OwnerReportsScreen(businessId: widget.businessId, isOwner: true, sharedBottomNavigationBar: dock);
    } else {
      if (widget.roleCode != 'owner' || !OwnerPayrollScreen.enabled) return;
      page = section == ShopNavigationSection.employees
          ? EmployeesSettingsScreen(
              businessId: widget.businessId,
              isOwner: true,
              sharedBottomNavigationBar: dock,
            )
          : OwnerPayrollScreen(
              sharedBottomNavigationBar: dock,
              businessId: widget.businessId,
              globalTasks: section == ShopNavigationSection.tasks,
              reportsOnly: section == ShopNavigationSection.reports,
            );
    }
    Navigator.push<void>(context, MaterialPageRoute(builder: (_) => _pageAccent(section, page)));
  }

  @override
  Widget build(BuildContext context) {
    final activeColor = _navigationColors.value[ShopNavigationSection.values[_index]] ??
        _sectionColors[_index];
    final isHome = _index == 0;
    final roleStyle = employeeRoleStyle(_roleLabel);
    Widget buildPage(int index) {
      if (index == 0) {
        return HomeScreen(
          onCustomersTap: () => _goTo(1),
          onAppointmentsTap: () => _goTo(5),
          websiteAppointmentCount: _websiteAppointmentCount,
          onWebsiteAppointmentsTap: _openWebsiteRequests,
          onJobsTap: () => _goTo(2),
          onInvoicesTap: () => _goTo(4),
          onMoreTap: () => _goTo(7),
          dashboardTasks: OwnerPayrollScreen.enabled ? _dashboardTasks : null,
          onOpenOwnerSection: (section) => _selectDockSection(section, nested: false),
          estimatesNavigationBar: _shellNavigationBar(nested: true),
          navigationColors: _navigationColors.value,
          businessId: widget.businessId,
          roleCode: widget.roleCode,
          jobsCount: _homeJobsCount,
          appointmentsCount: _homeAppointmentsCount,
          customersNewCount: _homeCustomersNewCount,
          estimatesOpenCount: _homeEstimatesOpenCount,
          invoicesOpenCount: _homeInvoicesOpenCount,
          attentionRefreshToken: _homeAttentionRefreshToken,
          homeEntryToken: _homeEntryToken,
        );
      }
      if (index == 1) {
        final focused = _focusedCustomerIds;
        if (focused != null && _customerNotifications != null) {
          return NewCustomersScreen(
            key: ValueKey('customer-review-$_customersRefreshToken'),
            businessId: widget.businessId,
            roleCode: widget.roleCode,
            customerIds: focused,
            notifications: _customerNotifications!,
            detailBottomNavigationBar: _shellNavigationBar(nested: true),
            onViewAll: _viewAllCustomers,
          );
        }
        return CustomersScreen(
          businessId: widget.businessId,
          roleCode: widget.roleCode,
          refreshToken: _customersRefreshToken,
          onCustomerReviewed: (id) => unawaited(_reviewCustomer(id)),
          detailBottomNavigationBar: _shellNavigationBar(nested: true),
        );
      }
      if (index == 2) {
        // Deliver a fresh refreshToken even when Jobs is already selected.
        // Reusing the cached Widget bypasses JobsScreen.didUpdateWidget.
        return JobsScreen(
          businessId: widget.businessId,
          roleCode: widget.roleCode,
          refreshToken: _jobsRefreshToken,
          defaultToOpen: true,
          onJobsChanged: _refreshHomeJobsCount,
          jobDetailBottomNavigationBar: _shellNavigationBar(nested: true),
        );
      }
      if (index == 3 || index == 4) {
        return DocumentsScreen(
          roleCode: widget.roleCode,
          businessId: widget.businessId,
          kind: index == 3 ? 'estimate' : 'invoice',
          isOwner: widget.roleCode == 'owner',
          canManageExpenses: index == 4 &&
              <String>{'owner', 'manager', 'office'}.contains(widget.roleCode),
          showAppBar: false,
          sharedBottomNavigationBar:
              index == 3 ? _shellNavigationBar(nested: true) : null,
          // The Shell owns the list dock. Detail routes are pushed above
          // this Shell and need their own navigation dock to leave invoices.
          detailBottomNavigationBar: _shellNavigationBar(nested: true),
          dockDefaultsToOpen: true,
          dockResetToken: index == 3 ? _estimatesDockReset : _invoicesDockReset,
        );
      }
      if (index == 5) {
        return AppointmentsScreen(
          businessId: widget.businessId,
          roleCode: widget.roleCode,
          dockResetToken: _scheduleDockReset,
          bookedDay: _bookedScheduleDay,
        );
      }
      if (index == 6) {
        return ExpensesScreen(
          businessId: widget.businessId,
          roleCode: widget.roleCode,
          showAppBar: false,
          dockResetToken: _expensesDockReset,
        );
      }
      return _lazyPages.putIfAbsent(index, () {
        switch (index) {
          case 5:
            return AppointmentsScreen(
              businessId: widget.businessId,
              roleCode: widget.roleCode,
            );
          case 3:
            return DocumentsScreen(
              roleCode: widget.roleCode,
              businessId: widget.businessId,
              kind: 'estimate',
              isOwner: widget.roleCode == 'owner',
              canManageExpenses: false,
              showAppBar: false,
              sharedBottomNavigationBar: _shellNavigationBar(nested: true),
            );
          case 6:
            return ExpensesScreen(businessId: widget.businessId, roleCode: widget.roleCode, showAppBar: false);
          case 4:
            return DocumentsScreen(
              roleCode: widget.roleCode,
              businessId: widget.businessId,
              kind: 'invoice',
              isOwner: widget.roleCode == 'owner',
              canManageExpenses: <String>{'owner', 'manager', 'office'}.contains(widget.roleCode),
              showAppBar: false,
            );
          default:
            return MoreScreen(
              businessId: widget.businessId,
              businessName: _businessName,
              roleCode: widget.roleCode,
              onSettingsTap: () => _selectDockSection(ShopNavigationSection.settings, nested: false),
              onReportsTap: () => _selectDockSection(ShopNavigationSection.reports, nested: false),
              onBusinessNameChanged: (name) =>
                  setState(() => _businessName = name),
            );
        }
      });
    }

    return StaleKeyboardInsetGuard(
      child: Scaffold(
      appBar: isHome ? null : AppBar(
        backgroundColor: activeColor.withValues(alpha: 0.08),
        titleSpacing: 10,
        toolbarHeight: 78,
        title: Row(
          children: [
            const BriskersLogo(height: 44, maxWidth: 148),
            const Spacer(),
            ConnectionHeaderToggle(businessId: widget.businessId),
          ],
        ),
        actions: [
          if (widget.roleCode.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: roleStyle.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _roleLabel,
                    style: TextStyle(
                      color: roleStyle.color,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: RetainedModuleStack(
        key: ValueKey('${widget.businessId}:${widget.roleCode}'),
        index: _index,
        itemCount: _sectionColors.length,
        itemBuilder: (_, index) =>
            _pageAccent(ShopNavigationSection.values[index], buildPage(index)),
      ),
      bottomNavigationBar: RepaintBoundary(child: _shellNavigationBar()),
      ),
    );
  }
}

