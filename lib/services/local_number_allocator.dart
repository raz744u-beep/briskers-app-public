import 'package:drift/drift.dart';
import '../local/briskers_local_database.dart';
import 'local_number_evidence.dart';

/// Device-local numbering. Call from the same transaction as record creation or
/// deletion. A released old number is available only by explicit assignment.
class LocalNumberAllocator {
  LocalNumberAllocator(this.db);
  final BriskersLocalDatabase db;

  Future<void> ensureSchema() async {
    await db.customStatement('CREATE TABLE IF NOT EXISTS local_number_counters '
      '(business_id TEXT NOT NULL, kind TEXT NOT NULL, next_number INTEGER NOT NULL, '
      'PRIMARY KEY(business_id,kind))');
    await db.customStatement('CREATE TABLE IF NOT EXISTS local_number_reservations '
      '(business_id TEXT NOT NULL, kind TEXT NOT NULL, number INTEGER NOT NULL, '
      'entity_id TEXT NOT NULL, active INTEGER NOT NULL, '
      'PRIMARY KEY(business_id,kind,number))');
  }

  (String, String, String) _table(String kind) => switch(kind) {
    'estimate' => ('local_documents','document_number'," AND kind='estimate'"),
    'invoice' => ('local_documents','document_number'," AND kind='invoice'"),
    'job' => ('local_jobs','job_number',''),
    _ => throw ArgumentError('Unsupported number kind'),
  };
  static int? parseJobNumber(Object? raw) {
    final value = raw?.toString().trim().toUpperCase()
        .replaceFirst(RegExp(r'^J-?'), '') ?? '';
    return RegExp(r'^\d+$').hasMatch(value) ? int.tryParse(value) : null;
  }

  int? _parse(Object? raw, String kind) {
    if (kind == 'job') return parseJobNumber(raw);
    var value = raw?.toString().trim() ?? '';
    if (kind == 'estimate') {
      value = value.toUpperCase().replaceFirst(RegExp(r'^E-'), '');
    } else if (kind == 'invoice') {
      value = value.toUpperCase().replaceFirst(RegExp(r'^(?:I-|MB-)'), '');
    }
    return RegExp(r'^\d+$').hasMatch(value) ? int.tryParse(value) : null;
  }
  String display(String kind, int number) => switch(kind) { 'job' => 'J-$number', 'estimate' => 'E-$number', _ => '$number' };

  Future<Map<int,Set<String>>> _used(String business, String kind,
      {List<Map<String,dynamic>>? snapshots}) async {
    final (table,column,predicate)=_table(kind);
    final rows=await db.customSelect('SELECT id,$column AS number,sync_state,server_updated_at FROM $table '
      'WHERE business_id=?$predicate', variables:[Variable<String>(business)]).get();
    final cancelled = kind == 'estimate'
        ? const <String>{}
        : await LocalNumberEvidence.cancelledNumberOwners(db, business, kind);
    final used=<int,Set<String>>{};
    for(final row in rows) {
      final id = row.read<String>('id');
      if (cancelled.contains(id) && row.data['sync_state'] == 'pending' &&
          row.data['server_updated_at'] == null) {
        continue;
      }
      final number=_parse(row.data['number'],kind);
      if(number!=null) (used[number] ??= <String>{}).add(id);
    }
    if (kind == 'estimate') {
      // A synced estimate can be hidden locally while its server deletion
      // is still queued, including older imports with no reservation row.
      final pendingDeletes = await db.customSelect(
        "SELECT json_extract(payload_json,'\$.number') AS number,"
        "json_extract(payload_json,'\$.reservation_id') AS owner_id "
        "FROM sync_outbox WHERE business_id=? AND entity_type='estimate_delete' "
        "AND json_valid(payload_json)",
        variables: [Variable(business)],
      ).get();
      for (final row in pendingDeletes) {
        final number = _parse(row.data['number'], kind);
        final id = row.readNullable<String>('owner_id');
        if (number != null && id != null && id.isNotEmpty) {
          (used[number] ??= {}).add(id);
        }
      }
    }
    // A server list can omit a complete saved invoice. Its printed invoice
    // and job numbers are still occupied until an explicit local deletion.
    final evidence = snapshots ?? (kind == 'estimate'
        ? const <Map<String, dynamic>>[]
        : await LocalNumberEvidence.documents(db, business, numbersOnly:true));
    for (final detail in evidence) {
      if (kind == 'job') {
        final id = detail['job_id']?.toString() ?? '';
        final number = _parse(detail['job_number'], kind);
        if (id.isNotEmpty && number != null) {
          (used[number] ??= <String>{}).add(id);
        }
      } else if (detail['kind'] == kind) {
        final number = _parse(detail['document_number'], kind);
        if (number != null) (used[number] ??= <String>{}).add(detail['id'].toString());
      }
    }
    return used;
  }
  Future<int> _next(String business,String kind, {Map<int,Set<String>>? usedNumbers}) async {
    final rows=await db.customSelect('SELECT next_number FROM local_number_counters '
      'WHERE business_id=? AND kind=?',variables:[Variable<String>(business),Variable<String>(kind)]).get();
    if (rows.isNotEmpty && kind != 'estimate') return rows.single.read<int>('next_number');
    final used=usedNumbers ?? await _used(business,kind);
    final stored = rows.singleOrNull?.read<int>('next_number');
    var next = stored ?? 1;
    for (final number in used.keys) {
      if (number >= next) next = number + 1;
    }
    if (kind == 'estimate') {
      final held = await db.customSelect(
        'SELECT MAX(number) AS highest FROM local_number_reservations '
        'WHERE business_id=? AND kind=? AND active=1',
        variables: [Variable(business), Variable(kind)],
      ).getSingle();
      final highest = held.readNullable<int>('highest');
      if (highest != null && highest >= next) next = highest + 1;
      if (await _markEstimateTailChecked(business) && next == stored && next > 1) {
        // Older versions could raise the counter again after a successful
        // release. Recover only its explicitly released, unused immediate
        // predecessor. A pending delete or an ordinary gap cannot qualify.
        final released = await db.customSelect(
          "SELECT 1 FROM local_number_reservations WHERE business_id=? "
          "AND kind='estimate' AND number=? AND active=0",
          variables: [Variable(business), Variable(next - 1)],
        ).getSingleOrNull();
        if (released != null &&
            !used.containsKey(next - 1) &&
            (highest == null || highest < next - 1)) {
          next--;
        }
      }
    }
    await db.customStatement('INSERT INTO local_number_counters VALUES (?,?,?) '
      'ON CONFLICT(business_id,kind) DO UPDATE SET next_number=excluded.next_number',[business,kind,next]);
    return next;
  }
  Future<bool> _markEstimateTailChecked(String business) async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS local_estimate_reuse_upgrade '
      '(business_id TEXT PRIMARY KEY NOT NULL)',
    );
    return await db.customUpdate(
      'INSERT OR IGNORE INTO local_estimate_reuse_upgrade VALUES (?)',
      variables: [Variable(business)],
    ) == 1;
  }

  Future<Set<int>> occupiedNumbers(String business, String kind) async {
    await ensureSchema();
    final used = await _used(business, kind);
    final reserved = await db.customSelect(
      "SELECT number FROM local_number_reservations "
      "WHERE business_id=? AND kind=? AND active=1",
      variables: [Variable(business), Variable(kind)],
    ).get();
    return {...used.keys, for (final row in reserved) row.read<int>('number')};
  }

  /// Only explicit releases are offered; a gap alone is never evidence.
  Future<List<int>> availableNumbers(String business, String kind) async {
    await ensureSchema();
    final used = await _used(business, kind);
    final rows = await db.customSelect(
      'SELECT number FROM local_number_reservations '
      'WHERE business_id=? AND kind=? AND active=0 ORDER BY number',
      variables: [Variable<String>(business), Variable<String>(kind)],
    ).get();
    return [
      for (final row in rows)
        if (row.read<int>('number') > 0 &&
            row.read<int>('number') <= 999999999 &&
            !used.containsKey(row.read<int>('number')))
          row.read<int>('number'),
    ];
  }

  /// One consistent local inventory for the prefills shown together. Creation
  /// still revalidates current ownership and reservations in its transaction.
  Future<({List<int> invoices, List<int> jobs, int nextInvoice, int nextJob})>
      invoicePreview(String business) => db.transaction(() async {
    await ensureSchema();
    final evidence=await LocalNumberEvidence.documents(db,business,numbersOnly:true);
    final result=<String,({List<int> available,int next})>{};
    for(final kind in ['invoice','job']) {
      final used=await _used(business,kind,snapshots:evidence);
      final released=await db.customSelect('SELECT number FROM local_number_reservations '
        'WHERE business_id=? AND kind=? AND active=0 ORDER BY number',
        variables:[Variable(business),Variable(kind)]).get();
      var next=await _next(business,kind,usedNumbers:used);
      while(await _occupied(business,kind,next,'',usedNumbers:used)) { next++; }
      result[kind]=(available:[for(final row in released)
        if(row.read<int>('number')>0 && row.read<int>('number')<=999999999 &&
            !used.containsKey(row.read<int>('number'))) row.read<int>('number')],next:next);
    }
    return (invoices:result['invoice']!.available,jobs:result['job']!.available,
      nextInvoice:result['invoice']!.next,nextJob:result['job']!.next);
  });

  Future<int> nextNumber(String business,String kind) async => db.transaction(() async {
    await ensureSchema();
    final used = await _used(business,kind);
    var value=await _next(business,kind,usedNumbers:used);
    while(await _occupied(business,kind,value,'',usedNumbers:used)) { value++; }
    return value;
  });
  /// A correction uses a new number above known records and reservations;
  /// historical gaps and released printed numbers are never guessed free.
  Future<int> nextFreshNumber(String business, String kind) => db.transaction(() async {
    await ensureSchema();
    final used = await _used(business, kind);
    var next = await _next(business, kind, usedNumbers: used);
    for (final number in used.keys) {
      if (number >= next) next = number + 1;
    }
    final held = await db.customSelect(
      'SELECT MAX(number) AS highest FROM local_number_reservations WHERE business_id=? AND kind=?',
      variables: [Variable(business), Variable(kind)],
    ).getSingle();
    final highest = held.readNullable<int>('highest');
    if (highest != null && highest >= next) next = highest + 1;
    if (next > 999999999) throw StateError('No new numbers remain in the supported range.');
    return next;
  });
  Future<void> setNextNumber(String business,String kind,int value) async {
    if(value<1 || value>999999999) throw StateError('Enter a number from 1 to 999,999,999.');
    await db.transaction(() async {
      await ensureSchema();
      _table(kind);
      if (kind == 'estimate') await _markEstimateTailChecked(business);
      await db.customStatement('INSERT INTO local_number_counters VALUES (?,?,?) '
        'ON CONFLICT(business_id,kind) DO UPDATE SET next_number=excluded.next_number',[business,kind,value]);
    });
  }
  Future<bool> _occupied(String business,String kind,int number,String entity,
      {Map<int,Set<String>>? usedNumbers}) async {
    final used=usedNumbers ?? await _used(business,kind);
    if(used[number]?.any((id)=>id!=entity) == true) return true;
    final rows=await db.customSelect('SELECT entity_id FROM local_number_reservations '
      'WHERE business_id=? AND kind=? AND number=? AND active=1',variables:[
        Variable<String>(business),Variable<String>(kind),Variable<int>(number)]).get();
    return rows.any((r)=>r.read<String>('entity_id')!=entity);
  }
  Future<int> allocate(String business,String kind,String entity,{int? requested}) async {
    return db.transaction(() async {
      await ensureSchema();
      if (kind == 'estimate') {
        final saved = await db.customSelect(
          'SELECT number FROM local_number_reservations '
          "WHERE business_id=? AND kind='estimate' AND entity_id=? AND active=1",
          variables: [Variable(business), Variable(entity)],
        ).getSingleOrNull();
        if (saved != null) return saved.read<int>('number');
      }
      final used = await _used(business,kind);
      var next=await _next(business,kind,usedNumbers:used);
      var number=requested ?? next;
      if(number<1 || number>999999999) throw StateError('Enter a number from 1 to 999,999,999.');
      if(requested!=null && await _occupied(business,kind,number,entity,usedNumbers:used)) {
        throw StateError('That number is already used by another $kind.');
      }
      while(await _occupied(business,kind,number,entity,usedNumbers:used)) { number++; }
      if(number>999999999) throw StateError('No invoice numbers remain in the supported range.');
      await db.customStatement('INSERT INTO local_number_reservations '
        '(business_id,kind,number,entity_id,active) VALUES (?,?,?,?,1) '
        'ON CONFLICT(business_id,kind,number) DO UPDATE SET entity_id=excluded.entity_id,active=1',
        [business,kind,number,entity]);
      if(number>=next) {
        next=number+1;
        await db.customStatement('UPDATE local_number_counters SET next_number=? WHERE business_id=? AND kind=?',
          [next,business,kind]);
      }
      return number;
    });
  }
  /// Release the removed record's number, including pre-upgrade records. Only
  /// a free suffix at the current next number moves the automatic counter back.
  Future<void> release(String business,String kind,String entity,{Object? previousNumber}) async {
    await ensureSchema();
    final existing=await _used(business,kind);
    var prior=_parse(previousNumber,kind);
    for(final entry in existing.entries) { if(entry.value.contains(entity)) { prior ??= entry.key; } }
    if(prior!=null && !await _occupied(business,kind,prior,entity)) {
      await db.customStatement('INSERT INTO local_number_reservations '
        '(business_id,kind,number,entity_id,active) VALUES (?,?,?,?,1) '
        'ON CONFLICT(business_id,kind,number) DO UPDATE SET entity_id=excluded.entity_id,active=1',[business,kind,prior,entity]);
    }
    final rows=await db.customSelect('SELECT number FROM local_number_reservations '
      'WHERE business_id=? AND kind=? AND entity_id=? AND active=1',variables:[
        Variable<String>(business),Variable<String>(kind),Variable<String>(entity)]).get();
    var next=await _next(business,kind);
    for(final row in rows) {
      final number=row.read<int>('number');
      await db.customStatement('UPDATE local_number_reservations SET active=0 '
        'WHERE business_id=? AND kind=? AND number=?',[business,kind,number]);
      if(number==next-1) next=number;
    }
    final used=await _used(business,kind);
    while(next>1) {
      final candidate=next-1;
      if(used[candidate]?.any((id)=>id!=entity)==true) break;
      final released=await db.customSelect('SELECT active FROM local_number_reservations '
        'WHERE business_id=? AND kind=? AND number=?',variables:[
          Variable<String>(business),Variable<String>(kind),Variable<int>(candidate)]).get();
      if(released.isEmpty || released.single.read<int>('active')!=0) break;
      next=candidate;
    }
    await db.customStatement('UPDATE local_number_counters SET next_number=? WHERE business_id=? AND kind=?',
      [next,business,kind]);
  }
}
