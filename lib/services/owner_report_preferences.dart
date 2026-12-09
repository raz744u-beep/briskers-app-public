import 'dart:convert';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/owner_report_models.dart';

class OwnerReportPreferences {
  const OwnerReportPreferences(this.business);
  final String business;
  String get _key => 'owner_reports_overview_v1:$business';
  static final Map<String, Future<void>> _writes = {};
  static final _overviewChanges = StreamController<String>.broadcast();
  static Stream<String> get overviewChanges => _overviewChanges.stream;

  Future<Map<String, dynamic>> _read({bool awaitWrites = true}) async {
    if (awaitWrites) await _writes[_key];
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    try { return raw == null ? {} : Map<String, dynamic>.from(jsonDecode(raw) as Map); }
    catch (_) { return {}; }
  }
  Future<List<OwnerReportMetric>> tiles() async {
    final saved = (await _read())['tiles'];
    const defaults = OwnerReportMetric.overviewDefaults;
    if (saved is! List ||
        (saved.length != OwnerReportMetric.defaults.length &&
            saved.length != defaults.length)) {
      return [...defaults];
    }
    return [
      for (var i = 0; i < defaults.length; i++)
        if (i < saved.length)
          OwnerReportMetric.values.where((metric) => metric.name == saved[i])
              .firstOrNull ?? defaults[i]
        else
          defaults[i],
    ];
  }
  Future<void> saveTiles(List<OwnerReportMetric> tiles) async {
    if (tiles.length != OwnerReportMetric.overviewDefaults.length) {
      throw ArgumentError('Choose six tiles.');
    }
    await _patch({'tiles': tiles.map((v) => v.name).toList()});
    _overviewChanges.add(business);
  }
  Future<ReportPeriod> period(DateTime now) async {
    final data = await _read();
    final preset = data['preset']?.toString() ?? 'thisMonth';
    if (preset != 'custom') return ReportPeriod.preset(preset, now);
    final start = DateTime.tryParse(data['start']?.toString() ?? '');
    final end = DateTime.tryParse(data['end']?.toString() ?? '');
    return start == null || end == null || start.isAfter(end)
        ? ReportPeriod.preset('thisMonth', now) : ReportPeriod(start, end);
  }
  Future<void> savePeriod(ReportPeriod period) async {
    await _patch({
      'preset': period.preset,
      'start': period.start.toIso8601String(),
      'end': period.end.toIso8601String(),
    });
    _overviewChanges.add(business);
  }

  Future<({
    ReportTransactionBasis? view,
    Map<ReportTransactionBasis, bool> newestFirst,
  })> registerOptions() async {
    final data = await _read();
    return (
      view: ReportTransactionBasis.values
          .where((basis) => basis.name == data['registerView']).firstOrNull,
      newestFirst: {
        for (final basis in ReportTransactionBasis.values)
          if (data['registerNewestFirst:${basis.name}'] case final bool choice)
            basis: choice,
      },
    );
  }

  Future<void> saveRegisterView(ReportTransactionBasis basis) =>
      _patch({'registerView': basis.name});

  Future<void> saveRegisterDateOrder(ReportTransactionBasis basis, bool newestFirst) =>
      _patch({'registerNewestFirst:${basis.name}': newestFirst});

  Future<Map<String, bool>> yearEndPeople(int year) async {
    final raw = (await _read())['yearEndPeople_$year'];
    if (raw is! Map) return {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is bool)
          entry.key as String: entry.value as bool,
    };
  }

  Future<void> saveYearEndPeople(int year, Map<String, bool> people) =>
      _patch({'yearEndPeople_$year': people});

  Future<void> _patch(Map<String, dynamic> patch) {
    final previous = _writes[_key] ?? Future<void>.value();
    final finished = Completer<void>();
    _writes[_key] = finished.future;
    return () async {
      try {
        await previous;
        final value = {...await _read(awaitWrites: false), ...patch};
        await _save(value);
      } finally {
        // Complete the queue before returning to the caller. Failed saves
        // report their error while allowing the next independent edit to run.
        finished.complete();
        if (identical(_writes[_key], finished.future)) _writes.remove(_key);
      }
    }();
  }
  Future<void> _save(Map<String, dynamic> value) async {
    final ok = await (await SharedPreferences.getInstance()).setString(_key, jsonEncode(value));
    if (!ok) throw StateError('Report preferences could not be saved.');
  }
}
