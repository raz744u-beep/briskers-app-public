import 'dart:async';

import 'package:briskers_app/core/briskers_i18n.dart';
import 'package:briskers_app/core/connection_mode.dart';
import 'package:briskers_app/screens/appointments_screen.dart';
import 'package:briskers_app/local/briskers_local_database.dart';
import 'package:briskers_app/local/local_database_provider.dart';
import 'package:briskers_app/screens/jobs/job_detail_screen.dart';
import 'package:drift/native.dart';
import 'package:briskers_app/services/appointment_sync_service.dart';
import 'package:briskers_app/services/briskers_api.dart';
import 'package:briskers_app/services/job_status_local_events.dart';
import 'package:briskers_app/services/job_summary_visibility.dart';
import 'package:briskers_app/services/local_appointment_repository.dart';
import 'package:briskers_app/services/offline_job_admin_service.dart';
import 'package:briskers_app/widgets/briskers_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> appointmentRow(String customer) => {
  'id': customer,
  'customer': customer,
  'status': 'confirmed',
  'title': 'Inspection',
  'starts_at': DateTime.now().toIso8601String(),
  'sync_state': 'synced',
};

class _Appointments extends LocalAppointmentRepository {
  _Appointments(BriskersLocalDatabase db) : super(database: db);
  final calls = <({String filter, String? search})>[];
  Completer<List<Map<String, dynamic>>>? delayedSearch;
  bool fresh = false;
  bool bootstrapped = true;
  bool canCheckIn = false;
  bool checkInPending = false;
  String? localId;
  String syncState = 'synced';
  String status = 'confirmed';
  String? checkedInJob;
  String? linkedJobStatus;
  String title = 'Inspection';
  String? description;
  List<Map<String, dynamic>> savedEstimates = const [];

  @override
  Future<List<Map<String, dynamic>>> matchingEstimates(
    String businessId,
    Map<String, dynamic> appointment,
    List<Map<String, dynamic>> matchingJobs,
  ) async => savedEstimates;

  @override
  Future<Map<String, dynamic>?> appointment(
    String businessId,
    String appointmentId,
  ) async => {
    'id': appointmentId,
    'job_id': checkedInJob,
    'sync_state': syncState,
  };

  @override
  Future<bool> hasBootstrap(String businessId) async => bootstrapped;

  @override
  Future<List<Map<String, dynamic>>> appointments(
    String businessId, {
    String filter = 'all',
    String? search,
    int pastLimit = 30,
  }) async {
    calls.add((filter: filter, search: search));
    if (search == 'old' && delayedSearch != null) return delayedSearch!.future;
    return [
      {
        ...appointmentRow(
          '${fresh ? 'Fresh' : 'Saved'} $filter ${search ?? ''}',
        ),
        'title': title,
        'description': description,
        'can_check_in': canCheckIn,
        'check_in_pending': checkInPending,
        if (localId != null) 'id': localId,
        'status': status,
        'sync_state': syncState,
        'job_id': checkedInJob,
        'linked_job_status': linkedJobStatus,
      },
    ];
  }
}

class _Sync extends AppointmentSyncService {
  _Sync(this.db) : super(database: db);
  final BriskersLocalDatabase db;
  int flushes = 0;
  int pulls = 0;
  bool fail = false;
  Completer<void>? delayedPull;
  VoidCallback? onPull;
  VoidCallback? onCheckIn;
  int checkIns = 0;
  VoidCallback? onNoShow;
  ValueChanged<String>? onLocalJob;

  @override
  Future<String> queueLocalJobCheckIn(
    String businessId,
    String appointmentId, {
    String? existingJobId,
  }) async {
    await queueCheckIn(businessId, appointmentId);
    final id = await OfflineJobAdminService(database: db).queueJobCreate(
      businessId,
      customerId: 'customer',
      customerName: 'Saved customer',
      title: 'Inspection',
    );
    onLocalJob?.call(id);
    return id;
  }

  @override
  Future<void> queueNoShow(String businessId, String appointmentId,
      {required bool canManage}) async => onNoShow?.call();

  @override
  Future<void> flushNoShows(String businessId) async {}

  @override
  Future<void> queueCheckIn(
    String businessId,
    String appointmentId, {
    bool allowServerJob = true,
  }) async {
    checkIns++;
    onCheckIn?.call();
  }

  @override
  Future<Map<String, String>> flush(
    String businessId, {
    bool requireLocalJob = false,
  }) async {
    flushes++;
    if (fail) throw StateError('Service unavailable');
    return {};
  }

  @override
  Future<void> pull(String businessId) async {
    pulls++;
    await delayedPull?.future;
    onPull?.call();
  }
}

class _Api extends BriskersApi {
  int dashboards = 0;
  int statusUpdates = 0;

  @override
  Future<void> setAppointmentStatus(
    String businessId,
    String appointmentId,
    String status,
  ) async {
    statusUpdates++;
  }

  @override
  Future<Map<String, dynamic>> dashboard(String businessId, String day) async {
    dashboards++;
    return {'pending_appointment_requests': 2};
  }
}

class _Visibility extends JobSummaryVisibility {
  _Visibility(String businessId, this.onQuarantine, BriskersLocalDatabase db)
    : super(businessId: businessId, onQuarantine: onQuarantine, database: db);

  final ValueChanged<Set<String>> onQuarantine;
  final blocked = <String>{};

  void quarantine(String id) {
    blocked.add(id);
    beginLoad();
    onQuarantine({id});
  }

  @override
  Future<List<Map<String, dynamic>>> filter(
    Iterable<Map<String, dynamic>> rows, {
    String jobIdKey = 'id',
    bool cached = false,
  }) async =>
      JobSummaryVisibility.withoutJobs(rows, blocked, jobIdKey: jobIdKey);
}

void main() {
  var sequence = 0;
  late String businessId;
  late BriskersLocalDatabase db;
  late _Appointments repository;
  late _Sync sync;
  late _Api api;
  late _Visibility visibility;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.auto,
    );
    await BriskersLanguageController.instance.setLanguage('en');
    // The entry-refresh guard is deliberately scoped to a business.
    businessId = 'appointments-loading-${sequence++}';
    db = BriskersLocalDatabase(NativeDatabase.memory());
    repository = _Appointments(db);
    sync = _Sync(db);
    api = _Api();
  });

  tearDown(() async {
    await db.close();
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.auto,
    );
  });

  Future<void> show(
    WidgetTester tester, {
    int dockResetToken = 0,
    String roleCode = 'owner',
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppointmentsScreen(
            businessId: businessId,
            roleCode: roleCode,
            dockResetToken: dockResetToken,
            repository: repository,
            appointmentSync: sync,
            api: api,
            visibilityFactory: (business, onQuarantine) =>
                visibility = _Visibility(business, onQuarantine, db),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  Future<void> filter(WidgetTester tester, String label) async {
    await tester.tap(find.widgetWithText(Tab, label));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String value) async {
    await tester.enterText(find.byType(TextField), value);
    await tester.pumpAndSettle();
  }

  testWidgets('No show is available from a saved appointment while offline', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await BriskersConnectionModeController.instance.setMode(BriskersConnectionMode.offline);
    sync.onNoShow = () {
      repository.status = 'no_show';
      repository.syncState = 'pending';
    };
    await show(tester);
    await tester.tap(find.text('Saved today '));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('noShow')));
    await tester.pumpAndSettle();
    expect(find.text(tr('noShow')), findsOneWidget);
    expect(find.text('Saved today '), findsOneWidget);
    expect(api.statusUpdates, 0);
    expect(sync.pulls, 0);
  });

  testWidgets(
    'cached appointments paint before sync without an offline warning',
    (tester) async {
      sync.delayedPull = Completer<void>();
      await show(tester);
      expect(find.text('Saved today '), findsOneWidget);
      expect(find.text('Showing saved appointments.'), findsOneWidget);
      expect(find.text(tr('savedAppointmentsOffline')), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(sync.pulls, 1);
      expect(api.dashboards, 0);

      sync.delayedPull!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Showing saved appointments.'), findsNothing);
      expect(api.dashboards, 1);
    },
  );

  testWidgets('filter, search, clear and repeated filter taps stay local', (
    tester,
  ) async {
    await show(tester);
    final flushes = sync.flushes;
    final pulls = sync.pulls;
    final dashboards = api.dashboards;
    await filter(tester, tr('all'));
    await search(tester, 'brakes');
    await search(tester, 'brakes@example.com');
    expect(repository.calls.last, (
      filter: 'all',
      search: 'brakes@example.com',
    ));
    expect(find.text('Saved all brakes@example.com'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    await filter(tester, tr('past'));
    await filter(tester, tr('all'));
    expect(repository.calls.last, (filter: 'all', search: null));
    expect(sync.flushes, flushes);
    expect(sync.pulls, pulls);
    expect(api.dashboards, dashboards);
    // Local filtering must not revoke readiness of a successful sync.
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);
    expect(find.text(tr('savedAppointmentsOffline')), findsNothing);
  });

  testWidgets(
    'background sync publishes the current query after filter changes',
    (tester) async {
      sync.delayedPull = Completer<void>();
      sync.onPull = () => repository.fresh = true;
      await show(tester);
      await filter(tester, tr('all'));
      await search(tester, 'current');
      expect(find.text('Saved all current'), findsOneWidget);

      sync.delayedPull!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Fresh all current'), findsOneWidget);
      expect(find.text('Saved today '), findsNothing);
      expect(sync.flushes, 1);
      expect(sync.pulls, 1);
      expect(api.dashboards, 1);
      expect(find.byType(PopupMenuButton<String>), findsOneWidget);
    },
  );

  testWidgets('a slow earlier search cannot overwrite the newest result', (
    tester,
  ) async {
    await show(tester);
    repository.delayedSearch = Completer<List<Map<String, dynamic>>>();
    await search(tester, 'old');
    await search(tester, 'new');
    expect(find.text('Saved today new'), findsOneWidget);
    repository.delayedSearch!.complete([appointmentRow('Stale result')]);
    await tester.pumpAndSettle();
    expect(find.text('Stale result'), findsNothing);
    expect(find.text('Saved today new'), findsOneWidget);
    expect(sync.pulls, 1);
  });

  testWidgets('manual refresh syncs while a fresh tab entry keeps its query', (
    tester,
  ) async {
    await show(tester);
    await filter(tester, tr('all'));
    await search(tester, 'saved query');
    await show(tester, dockResetToken: 1);
    expect(repository.calls.last, (filter: 'all', search: 'saved query'));
    expect(find.text('Saved all saved query'), findsOneWidget);
    expect(sync.pulls, 1);
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(sync.flushes, 2);
    expect(sync.pulls, 2);
    expect(api.dashboards, 2);
  });

  testWidgets('overlapping manual refresh requests share one sync', (
    tester,
  ) async {
    await show(tester);
    sync.delayedPull = Completer<void>();
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    final first = refresh.onRefresh();
    await tester.pump();
    final second = refresh.onRefresh();
    await tester.pump();
    expect(sync.flushes, 2);
    expect(sync.pulls, 2);
    sync.delayedPull!.complete();
    await Future.wait([first, second]);
    await tester.pumpAndSettle();
    expect(sync.pulls, 2);
  });

  testWidgets('a mutation during refresh gets a follow-up sync', (
    tester,
  ) async {
    await show(tester);
    sync.delayedPull = Completer<void>();
    final refresh = tester.widget<RefreshIndicator>(
      find.byType(RefreshIndicator),
    );
    final pendingRefresh = refresh.onRefresh();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('tentative')));
    await tester.pumpAndSettle();
    expect(api.statusUpdates, 1);
    expect(sync.pulls, 2);

    sync.delayedPull!.complete();
    await pendingRefresh;
    // The mutation handler is a separate async continuation from onRefresh.
    // Give its local read and trailing replay a frame before asserting.
    await tester.pump();
    await tester.pumpAndSettle();
    expect(sync.flushes, 3);
    expect(sync.pulls, 3);
  });

  testWidgets(
    'check-in already applied by an active refresh recovers its Job',
    (tester) async {
      repository.canCheckIn = true;
      sync.onCheckIn = () => repository.syncState = 'pending';
      await show(tester, roleCode: 'kiosk');
      sync.delayedPull = Completer<void>();
      sync.onPull = () {
        if (sync.checkIns > 0) {
          repository.checkedInJob = 'created-job';
          repository.syncState = 'synced';
        }
      };
      final pendingRefresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved today '));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check in'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check In'));
      await tester.pump();
      expect(sync.checkIns, 1);
      expect(sync.flushes, 2);

      sync.delayedPull!.complete();
      await pendingRefresh;
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Check-in completed.'), findsOneWidget);
      expect(find.textContaining('It will sync automatically'), findsNothing);
      expect(sync.flushes, 3);
      expect(sync.pulls, 3);
    },
  );

  testWidgets('appointment options show the saved estimate at phone width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    repository.localId = 'local-appointment-booked';
    repository.syncState = 'pending';
    repository.checkInPending = true;
    repository.savedEstimates = [
      {'id': 'saved-estimate', 'document_number': 'E-101'},
    ];
    await show(tester);
    await tester.tap(find.text('Saved today '));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue check-in'));
    await tester.pumpAndSettle();

    expect(find.byType(BriskersDialog), findsOneWidget);
    final estimate = find.widgetWithText(ListTile, 'Open estimate E-101');
    final create = find.widgetWithText(OutlinedButton, 'Create a new job');
    expect(estimate.hitTestable(), findsOneWidget);
    expect(create.hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(estimate).dy,
      lessThan(tester.getTopLeft(create).dy),
    );
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(BriskersDialog), findsNothing);
    expect(sync.checkIns, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline schedule previews work and opens the full description', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    const work = 'Check front brakes for noise on cold starts.\n'
        'Inspect the left front wheel and call before replacing parts.';
    repository
      ..title = 'Service appointment'
      ..description = work;
    await show(tester);
    final preview = find.text(work.replaceAll('\n', ' '));
    expect(tester.widget<Text>(preview).maxLines, 2);
    expect(find.text('Service appointment'), findsNothing);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(work)).maxLines, isNull);
    expect(find.text(work).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline job completion supersedes a queued arrival', (tester) async {
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    repository
      ..syncState = 'pending'
      ..checkInPending = true
      ..status = 'arrived'
      ..checkedInJob = 'job-1'
      ..linkedJobStatus = 'open';
    await show(tester);
    expect(find.text('Checked in'), findsOneWidget);

    for (final code in ['completed', 'open', 'closed']) {
      repository.linkedJobStatus = code;
      LocalJobStatusEvents.committed(LocalJobStatusChanged(
        businessId: businessId, jobId: 'job-1', code: code, name: code,
      ));
      await tester.pumpAndSettle();
      expect(find.text(code == 'open' ? 'Checked in' : 'Finished'), findsOneWidget);
    }
    await tester.tap(find.text('Saved today '));
    await tester.pumpAndSettle();
    expect(find.text('Checked in on this device'), findsNothing);
    expect(find.text('Open job'), findsOneWidget);
    expect(sync.flushes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a saved appointment immediately opens its local job at phone width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugUseLocalDatabase(db);
    addTearDown(() => debugUseLocalDatabase(null));
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    repository.localId = 'local-appointment-booked';
    repository.syncState = 'pending';
    repository.checkInPending = true;
    sync.onLocalJob = (jobId) {
      repository.checkedInJob = jobId;
      repository.status = 'arrived';
    };
    await show(tester);
    await tester.tap(find.text('Saved today '));
    await tester.pumpAndSettle();
    expect(find.text('Checked in on this device'), findsOneWidget);
    await tester.tap(find.text('Continue check-in'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Open job'));
    await tester.pumpAndSettle();
    final job = tester.widget<JobDetailScreen>(find.byType(JobDetailScreen));
    expect(job.jobId, repository.checkedInJob);
    expect(find.text('Saved customer'), findsWidgets);
    expect(sync.checkIns, 1);
    expect(sync.flushes, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'switching a stalled Force Online load offline paints cache immediately',
    (tester) async {
      await BriskersConnectionModeController.instance.setMode(
        BriskersConnectionMode.online,
      );
      sync.delayedPull = Completer<void>();
      await show(tester, settle: false);
      expect(find.byKey(const ValueKey('appointment-awaiting-server')),
          findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Saved today '), findsNothing);

      await BriskersConnectionModeController.instance.setMode(
        BriskersConnectionMode.offline,
      );
      await tester.pumpAndSettle();
      expect(find.text('Saved today '), findsOneWidget);
      expect(find.text(tr('savedAppointmentsOffline')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(sync.pulls, 1);
      sync.delayedPull!.complete();
      await tester.pumpAndSettle();
      expect(sync.pulls, 1);
    },
  );

  testWidgets('failed refresh keeps saved cards and reports refresh failure', (
    tester,
  ) async {
    sync.fail = true;
    await show(tester);
    expect(find.text('Saved today '), findsOneWidget);
    expect(
      find.text('Unable to refresh. Showing saved appointments.'),
      findsOneWidget,
    );
    // A failed server request is not proof that the device is offline.
    expect(find.text(tr('savedAppointmentsOffline')), findsNothing);
    await filter(tester, tr('all'));
    expect(sync.flushes, 1);
    expect(find.text('Saved all '), findsOneWidget);
    final statusMenu = find.byType(PopupMenuButton<String>);
    expect(statusMenu, findsOneWidget);
    final menu = tester.widget<PopupMenuButton<String>>(statusMenu);
    expect(menu.itemBuilder(tester.element(statusMenu)).map((item) =>
      (item as PopupMenuItem<String>).value), ['no_show']);
  });

  testWidgets('retained screen reacts to offline and online mode changes', (
    tester,
  ) async {
    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    await show(tester);
    expect(sync.flushes, 0);
    expect(sync.pulls, 0);
    expect(find.text(tr('savedAppointmentsOffline')), findsOneWidget);
    await search(tester, 'offline query');
    expect(sync.flushes, 0);

    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.auto,
    );
    await tester.pumpAndSettle();
    expect(sync.flushes, 1);
    expect(sync.pulls, 1);
    expect(find.text('Saved today offline query'), findsOneWidget);
    expect(find.text(tr('savedAppointmentsOffline')), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);

    await BriskersConnectionModeController.instance.setMode(
      BriskersConnectionMode.offline,
    );
    await tester.pumpAndSettle();
    expect(sync.flushes, 1);
    final statusMenu = find.byType(PopupMenuButton<String>);
    expect(statusMenu, findsOneWidget);
    final menu = tester.widget<PopupMenuButton<String>>(statusMenu);
    expect(menu.itemBuilder(tester.element(statusMenu)).map((item) =>
      (item as PopupMenuItem<String>).value), ['no_show']);
    expect(find.text(tr('savedAppointmentsOffline')), findsOneWidget);
  });

  testWidgets(
    'quarantine prevents a delayed local query from restoring a card',
    (tester) async {
      await show(tester);
      repository.delayedSearch = Completer<List<Map<String, dynamic>>>();
      await search(tester, 'old');
      visibility.quarantine('blocked-job');
      repository.delayedSearch!.complete([
        {...appointmentRow('Quarantined appointment'), 'job_id': 'blocked-job'},
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Quarantined appointment'), findsNothing);
    },
  );
}
