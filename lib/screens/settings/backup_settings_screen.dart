import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/briskers_colors.dart';
import '../../services/backup/backup_archive.dart';
import '../../services/backup/local_backup_service.dart';
import '../../widgets/briskers_dialog.dart';

class BackupSettingsScreen extends StatefulWidget {
  const BackupSettingsScreen({super.key, required this.businessId});
  final String businessId;
  @override
  State<BackupSettingsScreen> createState() => _BackupSettingsScreenState();
}

class _BackupSettingsScreenState extends State<BackupSettingsScreen> {
  String? _folder;
  Map<String, dynamic>? _status;
  bool _automatic = false, _weeklyFull = false, _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    LocalBackupService.backupsSaved.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    LocalBackupService.backupsSaved.removeListener(_load);
    super.dispose();
  }

  Future<void> _showBackupDetails(Map details) => showDialog<void>(
    context: context,
    builder: (context) => BriskersDialog(
      title: 'Backup details',
      content: _BackupDetails(details: details),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _folder = prefs.getString(LocalBackupService.rootKey);
      final raw = prefs.getString(LocalBackupService.statusKey);
      _status = raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
      _automatic = prefs.getBool(LocalBackupService.automaticKey) ?? false;
      _weeklyFull = prefs.getBool(LocalBackupService.weeklyFullKey) ?? false;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
      await _load();
    } catch (error) {
      if (mounted) {
        setState(
          () => _message =
              'Could not finish. ${LocalBackupService.failureMessage(error)}',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose() async {
    await LocalBackupService.authorize(widget.businessId);
    final folder = await LocalBackupService.chooseFolder();
    if (folder == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(LocalBackupService.rootKey, folder);
    await prefs.setString(LocalBackupService.businessKey, widget.businessId);
  }

  Future<void> _setBackupSchedule(String key, bool enabled) => _run(() async {
    await LocalBackupService.authorize(widget.businessId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(LocalBackupService.businessKey, widget.businessId);
    await prefs.setBool(key, enabled);
  });

  Future<void> _restore() async {
    final source = await LocalBackupService.inspect(widget.businessId);
    if (source == null) return;
    try {
      final manifest = await BackupArchive.verify(
        source,
        businessId: widget.businessId,
      );
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => BriskersDialog(
          title: 'Restore this backup?',
          content: Text(
            'Restore test passed.\n\nBackup: ${manifest['created_at']}\n'
            'Tables: ${(manifest['table_counts'] as Map).length}\n'
            'Files: ${(manifest['files'] as Map).length}\n'
            '${manifest['complete'] == true ? '' : '\nThis backup has missing-file warnings.\n'}'
            '\nThis replaces the app records after you close and reopen Briskers. '
            'A safety copy of the current database is kept. Sync stays off. '
            'Your sign-in and device authorization are kept on this device.',
          ),
          actions: [
            OutlinedButton(
              style: BriskersDialog.cancelStyle,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: BriskersDialog.confirmStyle(),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await LocalBackupService.requestRestore(widget.businessId, source);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => BriskersDialog(
          title: 'Ready to restore',
          content: const Text(
            'Close Briskers now, then reopen it to finish restoring. No records have been replaced yet.',
          ),
          actions: [
            FilledButton(
              style: BriskersDialog.confirmStyle(),
              onPressed: () => SystemNavigator.pop(),
              child: const Text('Close Briskers'),
            ),
          ],
        ),
      );
    } finally {
      // A queued restore needs its staged files on the next launch.
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(LocalBackupService.restoreRequest) == null) {
        await source.parent.delete(recursive: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Backup & Restore')),
    body: ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        const Text(
          'Keep a complete copy of the records and files stored on this device. Choose a folder in Internal storage for offline backups.',
        ),
        const SizedBox(height: 16),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            _status == null ? Icons.warning_amber : Icons.backup_outlined,
          ),
          title: Text(
            _status == null
                ? 'No verified backup yet'
                : _status!['complete'] == true
                ? 'Last successful backup'
                : 'Backup saved with warnings',
          ),
          subtitle: _status == null
              ? null
              : Text(
                  '${DateTime.parse(_status!['created_at'] as String).toLocal()}\n'
                  '${_status!['incremental'] == true ? 'Incremental' : 'Full'} · ${_status!['files']} files verified',
                ),
        ),
        if (_status?['summary'] case final Map details)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.list_alt_outlined),
              label: const Text('View backup details'),
              onPressed: () => _showBackupDetails(details),
            ),
          ),
        if (_status?['warnings'] is List)
          for (final warning in (_status!['warnings'] as List))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('$warning'),
            ),
        OutlinedButton.icon(
          style: BriskersDialog.cancelStyle,
          onPressed: _busy ? null : () => _run(_choose),
          icon: const Icon(Icons.folder_open),
          label: Text(
            _folder == null ? 'Choose backup folder' : 'Change backup folder',
          ),
        ),
        if (_folder != null)
          Text(
            'Selected folder: ${Uri.tryParse(_folder!)?.pathSegments.lastOrNull ?? _folder}\n'
            'Dated copies go inside Briskers_Backup / Backups.',
          ),
        const SizedBox(height: 12),
        FilledButton.icon(
          style: BriskersDialog.confirmStyle(),
          onPressed: _busy || _folder == null
              ? null
              : () => _run(() async {
                  await LocalBackupService.create(widget.businessId);
                }),
          icon: const Icon(Icons.save_outlined),
          label: const Text('Create Full Backup'),
        ),
        OutlinedButton.icon(
          style: BriskersDialog.cancelStyle,
          onPressed: _busy || _folder == null
              ? null
              : () => _run(() async {
                  await LocalBackupService.create(
                    widget.businessId,
                    incremental: true,
                  );
                }),
          icon: const Icon(Icons.backup_outlined),
          label: const Text('Create Incremental Backup'),
        ),
        const SizedBox(height: 12),
        ValueListenableBuilder<String>(
          valueListenable: LocalBackupService.progress,
          builder: (_, value, _) => Text(value),
        ),
        ValueListenableBuilder<BackupTransferProgress?>(
          valueListenable: LocalBackupService.transferProgress,
          builder: (context, update, child) => update == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    value: update.fraction,
                    color: BriskersColors.confirm,
                    semanticsLabel: 'Backup transfer and verification',
                  ),
                ),
        ),
        if (_message != null)
          Text(
            _message!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Daily incremental backup'),
          subtitle: const Text(
            'Runs while Briskers is open and requires an existing backup in the selected folder.',
          ),
          value: _automatic,
          onChanged: _busy || _folder == null
              ? null
              : (value) =>
                    _setBackupSchedule(LocalBackupService.automaticKey, value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Weekly full backup'),
          subtitle: const Text(
            'Saves a full copy while Briskers is open when a full backup is due.',
          ),
          value: _weeklyFull,
          onChanged: _busy || _folder == null
              ? null
              : (value) =>
                    _setBackupSchedule(LocalBackupService.weeklyFullKey, value),
        ),
        const Divider(),
        const Text(
          'Copy the original Expense IQ photos into Briskers for offline access '
          'and future backups. Select Internal storage / ExpenseIQ / photos. '
          'Keep the original folder until you verify a restored backup.',
        ),
        OutlinedButton.icon(
          style: BriskersDialog.cancelStyle,
          onPressed: _busy
              ? null
              : () => _run(
                  () => LocalBackupService.importExpenseIqOriginals(
                    widget.businessId,
                  ),
                ),
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Import Expense IQ Photos'),
        ),
        const Divider(),
        const Text(
          'To restore, select a dated backup folder containing backup-info.json. Briskers checks its files and tests a separate restored copy first.',
        ),
        OutlinedButton.icon(
          style: BriskersDialog.cancelStyle,
          onPressed: _busy ? null : () => _run(_restore),
          icon: const Icon(Icons.restore),
          label: const Text('Check & Restore Backup'),
        ),
        const SizedBox(height: 12),
        const Text(
          'Copy the entire Briskers_Backup folder to private storage off this device. An incremental restore may need files from earlier dated folders.',
        ),
      ],
    ),
  );
}

class _BackupDetails extends StatelessWidget {
  const _BackupDetails({required this.details});

  final Map details;

  static final _number = NumberFormat.decimalPattern();

  String _filesAndSize(String prefix) {
    final files = details['${prefix}_files'] as int;
    final bytes = details['${prefix}_bytes'] as int;
    final count = '${_number.format(files)} ${files == 1 ? 'file' : 'files'}';
    final size = bytes >= 1073741824
        ? '${(bytes / 1073741824).toStringAsFixed(2)} GiB'
        : bytes >= 1048576
        ? '${(bytes / 1048576).toStringAsFixed(2)} MiB'
        : '${_number.format(bytes)} bytes';
    return '$count · $size';
  }

  @override
  Widget build(BuildContext context) {
    final previous = details['previous_files'] is int;
    final previousDate = DateTime.tryParse(
      details['previous_at']?.toString() ?? '',
    );
    final records = details['record_changes'];
    final photosCopied = _number.format(details['photos_copied']);
    final photosReused = _number.format(details['photos_reused']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (previous) ...[
          _line('Previous restore point', _filesAndSize('previous')),
          if (previousDate != null)
            Text(DateFormat.yMMMd().add_jm().format(previousDate.toLocal())),
          const SizedBox(height: 10),
        ],
        _line('This restore point', _filesAndSize('current')),
        const SizedBox(height: 10),
        _line('Data written this run', _filesAndSize('written')),
        const SizedBox(height: 10),
        _line(
          'Photos',
          '$photosCopied copied${previous ? ' · $photosReused reused' : ''}',
        ),
        if (previous) ...[
          const Divider(height: 24),
          const Text(
            'Shop record changes',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          if (records is! Map)
            const Text(
              'Record counts could not be compared with the previous backup.',
            )
          else if (records.isEmpty)
            const Text('No changes found in the tracked shop records.')
          else
            for (final entry in records.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _line(
                  entry.key.toString(),
                  (entry.value as Map).entries
                      .where((count) => count.value != 0)
                      .map(
                        (count) =>
                            '${_number.format(count.value)} ${count.key}',
                      )
                      .join(' · '),
                ),
              ),
        ],
        const SizedBox(height: 10),
        const Text('File totals exclude the backup index.'),
      ],
    );
  }

  Widget _line(String title, String value) => Text.rich(
    TextSpan(
      children: [
        TextSpan(
          text: '$title\n',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        TextSpan(text: value),
      ],
    ),
  );
}
