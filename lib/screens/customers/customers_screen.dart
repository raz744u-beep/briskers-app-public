import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/briskers_i18n.dart';
import '../../core/connection_mode.dart';
import '../../core/briskers_colors.dart';
import '../../services/briskers_api.dart';
import '../../services/customer_vehicle_sync_service.dart';
import '../../services/local_customer_repository.dart';
import 'customer_detail_screen.dart';
import 'new_customer_screen.dart';

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({
    super.key,
    required this.businessId,
    required this.roleCode,
    this.refreshToken = 0,
    this.onCustomerReviewed,
    this.detailBottomNavigationBar,
  });

  final String businessId;
  final String roleCode;
  final int refreshToken;
  final ValueChanged<String>? onCustomerReviewed;
  final Widget? detailBottomNavigationBar;

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  static const _api = BriskersApi();
  final CustomerVehicleSyncService _sync =
      CustomerVehicleSyncService();
  final LocalCustomerRepository _localCustomers =
      LocalCustomerRepository();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  int _searchRequest = 0;
  int _loadRequest = 0;
  List<Map<String, dynamic>>? _rows;
  int _totalCustomers = 0;
  String? _error;
  bool _onlineReady = false;
  bool _showingLocal = false;
  bool _refreshFailed = false;
  bool get _canManageCustomers => const {'owner', 'manager', 'office'}.contains(widget.roleCode);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CustomersScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) {
      _load();
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _dismissSearchKeyboard() async {
    _searchFocus.unfocus();
    await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
  }

  Future<void> _load({bool refreshOnline = true}) async {
    final request = ++_loadRequest;
    final query = _search.text.trim();
    var localAvailable = false;
    bool current() => mounted && request == _loadRequest &&
        query == _search.text.trim();
    final forceOnline = BriskersConnectionModeController.instance.forceOnline;

    if (!forceOnline) {
      try {
        // Paint available saved customer rows before waiting for the total or
        // bootstrap bookkeeping. A slow count must not block the first frame.
        final rows = await _localCustomers.searchDirectory(
          widget.businessId,
          search: query.isEmpty ? null : query,
        );
        if (!current()) return;
        if (rows.isNotEmpty) {
          localAvailable = true;
          setState(() {
            _rows = rows;
            _showingLocal = true;
            _error = null;
          });
        }
        // The count is independent from painting the list. Preserve the last
        // known nonzero total until this business's actual count is read.
        unawaited(Future<void>(() async {
          try {
            final total = await _localCustomers.customerTotal(widget.businessId);
            final bootstrapped = await _localCustomers.hasBootstrap(widget.businessId);
            if (!current()) return;
            if (!_onlineReady && (bootstrapped || rows.isNotEmpty || total > 0)) {
              localAvailable = true;
              setState(() {
                _totalCustomers = total;
                _rows ??= rows;
                _showingLocal = !_onlineReady;
              });
            }
          } catch (_) {
            // Keep previously painted records while bookkeeping retries.
          }
        }));
      } catch (_) {
        // The online refresh below can still populate the local cache.
      }
    }

    if (!refreshOnline) return;

    if (BriskersConnectionModeController.instance.forceOffline) {
      if (!current()) return;
      setState(() {
        _rows ??= const <Map<String, dynamic>>[];
        _onlineReady = false;
        _showingLocal = true;
        _refreshFailed = false;
        _error = null;
      });
      return;
    }

    try {
      await _sync.pull(widget.businessId);
      final bootstrapped =
          await _localCustomers.hasBootstrap(widget.businessId);
      final results = await Future.wait<dynamic>([
        _localCustomers.searchDirectory(
          widget.businessId,
          search: query.isEmpty ? null : query,
        ),
        _localCustomers.customerTotal(widget.businessId),
      ]);

      if (!current()) return;
      setState(() {
        _rows = List<Map<String, dynamic>>.from(
          results[0] as List,
        );
        _totalCustomers = results[1] as int;
        _onlineReady = bootstrapped;
        _showingLocal = !bootstrapped;
        _refreshFailed = !bootstrapped;
        _error = null;
      });
    } catch (error) {
      if (!current()) return;
      // An unrelated interrupted bootstrap may have populated another
      // screen's cache since this request began. Keep any already displayed
      // customers instead of replacing them with a blank/error screen.
      final savedVisible = _rows != null && _rows!.isNotEmpty;
      setState(() {
        _onlineReady = false;
        _refreshFailed = true;
        _showingLocal = !forceOnline && (localAvailable || savedVisible);
        _rows ??= const <Map<String, dynamic>>[];
        _error = _friendlySyncError(error);
      });
    }
  }

  static String _friendlySyncError(Object error) {
    final description = error.toString().toLowerCase();
    if (description.contains('failed host lookup') ||
        description.contains('socketexception') ||
        description.contains('network is unreachable')) {
      return 'Cannot reach the Briskers server (network/DNS issue). '
          'Previously saved customers remain on this device. '
          'Check Wi-Fi or mobile data and refresh when connected.';
    }
    if (description.contains('timeout')) {
      return 'Customer download timed out. Saved customers are unchanged; '
          'retry after the connection stabilizes.';
    }
    return 'Customer download did not finish. Any locally saved customers '
        'remain available; try refreshing when the connection is stable.';
  }

  void _onSearchChanged(String _) {
    // Invalidate stale local/server results immediately, even while the
    // debounce runs. Clearing the field restores the local list at once.
    ++_loadRequest;
    ++_searchRequest;
    _searchDebounce?.cancel();
    if (_search.text.isEmpty) {
      unawaited(_runSearch());
    } else {
      _searchDebounce = Timer(
        const Duration(milliseconds: 250),
        _runSearch,
      );
    }
    if (mounted) setState(() {});
  }

  Future<void> _runSearch() async {
    final request = ++_searchRequest;
    final query = _search.text.trim();
    final forceOnline =
        BriskersConnectionModeController.instance.forceOnline;

    try {
      final rows = forceOnline
          ? await _api.customers(
              widget.businessId,
              search: query.isEmpty ? null : query,
            )
          : await _localCustomers.searchDirectory(
              widget.businessId,
              search: query.isEmpty ? null : query,
            );

      if (!mounted || request != _searchRequest) return;
      setState(() {
        _rows = rows;
        _showingLocal = !forceOnline && !_onlineReady;
        _error = null;
      });
      // A failed multi-page bootstrap can leave only a subset available
      // offline. A typed search may query authorized server customers while
      // the full local directory is still rebuilding. Never treat a limited
      // online search page as the complete customer total.
      if (query.isNotEmpty && !forceOnline && !_onlineReady &&
          !BriskersConnectionModeController.instance.forceOffline) {
        try {
          final authorized = await _api.customers(
            widget.businessId, search: query, limit: 100);
          if (!mounted || request != _searchRequest ||
              _search.text.trim() != query) {
            return;
          }
          setState(() {
            final matches = {
              for (final row in authorized) row['id']: row,
              for (final row in rows) row['id']: row,
            }.values.toList();
            matches.sort((a, b) => '${a['display_name']}'.toLowerCase()
                .compareTo('${b['display_name']}'.toLowerCase()));
            _rows = matches;
            _showingLocal = authorized.isEmpty;
            _error = null;
          });
        } catch (_) {
          // The local search results above stay usable if the remote read
          // times out or access is revoked. No guessed results are added.
        }
      }
    } catch (error) {
      if (!mounted || request != _searchRequest) return;
      setState(() => _error = error.toString());
    }
  }

  Future<void> _add() async {
    if (!_canManageCustomers) return;
    _searchFocus.unfocus();
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => NewCustomerScreen(businessId: widget.businessId, roleCode: widget.roleCode),
      ),
    );
    if (created == true) await _load();
  }

  Future<void> _openCustomer(Map<String, dynamic> customer) async {
    _searchFocus.unfocus();
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CustomerDetailScreen(
          businessId: widget.businessId,
          customerId: '${customer['id']}',
          roleCode: widget.roleCode,
          // This row is already visible and permission-scoped on the list.
          // It is only a read-only preview, never authoritative detail.
          initialCustomerSummary: Map<String, dynamic>.from(customer),
          sharedBottomNavigationBar: widget.detailBottomNavigationBar,
          onReviewed: () => widget.onCustomerReviewed?.call(customer['id'].toString()),
        ),
      ),
    );
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final accent = BriskersPageAccent.of(context) ?? BriskersColors.customersPage;
    final showNoMatches =
        _rows?.isEmpty == true && _search.text.trim().isNotEmpty && _error == null;
    return Stack(
      children: [
        Column(
          children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr('customers'),
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              if (_showingLocal &&
                  (BriskersConnectionModeController.instance.forceOffline ||
                      _refreshFailed))
                Tooltip(
                  message: _refreshFailed
                      ? 'Customer refresh needs attention; saved customers shown'
                      : 'Offline: showing saved customers',
                  child: const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: Icon(Icons.cloud_off_outlined,
                      size: 18, color: Color(0xFF667085)),
                  ),
                ),
              Text(
                _rows == null && _totalCustomers == 0
                    ? '${tr('total')} …'
                    : '${tr('total')} $_totalCustomers',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: accent,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: ListenableBuilder(
                  listenable: _searchFocus,
                  builder: (context, _) => SearchBar(
                    controller: _search,
                    focusNode: _searchFocus,
                    onTapOutside: (_) => _searchFocus.unfocus(),
                    textInputAction: TextInputAction.search,
                    hintText: tr(
                      BriskersConnectionModeController.instance.forceOnline
                          ? 'searchCustomers'
                          : 'searchCustomerDirectory',
                    ),
                    leading: Icon(Icons.search, color: accent),
                    trailing: [
                      if (_search.text.isNotEmpty)
                        TextFieldTapRegion(
                          child: IconButton(
                            tooltip: 'Clear customer search',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _search.clear();
                              _onSearchChanged('');
                            },
                          ),
                        ),
                      if (_searchFocus.hasFocus)
                        TextFieldTapRegion(
                          child: IconButton(
                            tooltip: 'Dismiss keyboard',
                            icon: const Icon(Icons.keyboard_hide_outlined),
                            onPressed: _dismissSearchKeyboard,
                          ),
                        ),
                    ],
                    onChanged: _onSearchChanged,
                    onSubmitted: (_) {
                      unawaited(_dismissSearchKeyboard());
                      _searchDebounce?.cancel();
                      _runSearch();
                    },
                  ),
                ),
              ),

            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: _rows == null
              ? Center(child: CircularProgressIndicator(color: accent))
              : RefreshIndicator(
                  onRefresh: _load,
                  color: accent,
                  child: ListView.builder(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(bottom: 96),
                    itemCount: showNoMatches ? 1 : _rows!.length,
                    itemBuilder: (context, index) {
                      if (showNoMatches) {
                        return Padding(
                          padding: const EdgeInsets.all(16),
                          child: Center(child: Text(tr('noCustomerSearchMatches'))),
                        );
                      }
                      final customer = _rows![index];
                      final rawPhone = '${customer['phone'] ?? ''}';
                      final email = '${customer['email'] ?? ''}';
                      final contact = <String>[
                        if (rawPhone.isNotEmpty) formatUsPhone(rawPhone),
                        if (email.isNotEmpty) email,
                      ].join(' • ');

                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor:
                              accent.withValues(alpha: 0.14),
                          child: Icon(
                            Icons.person,
                            color: accent,
                          ),
                        ),
                        title: Text(
                          '${customer['display_name'] ?? ''}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        subtitle: contact.isEmpty ? null : Text(contact),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (customer['problem_flag'] == true) ...[
                              const Icon(
                                Icons.flag,
                                color: Colors.red,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                            ],
                            Text(
                              '${customer['vehicle_count'] ?? 0} ${tr('cars')}',
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                        onTap: () => _openCustomer(customer),
                      );
                    },
                  ),
                ),
        ),
      ],
        ),
        if (_canManageCustomers && MediaQuery.viewInsetsOf(context).bottom == 0)
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.extended(
              heroTag: 'customers_screen-quick-create',
              tooltip: tr('addCustomer'),
              onPressed: _add,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              backgroundColor: accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('New',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
      ],
    );
  }
}
