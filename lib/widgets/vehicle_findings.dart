import 'package:flutter/material.dart';
import '../core/briskers_colors.dart';
import '../core/formatters.dart';
import '../core/module_modal_theme.dart';

typedef FindingAction = Future<void> Function(Map<String, dynamic> finding);

/// The same vehicle-level findings surface in Customer Profile and Job Detail.
/// Identity is always the finding ID, never its body or its originating job.
class VehicleFindings extends StatelessWidget {
  const VehicleFindings({
    super.key,
    required this.findings,
    required this.onEdit,
    required this.onAddPhotos,
    required this.onAddToJob,
    required this.onResolve,
    required this.onReopen,
    required this.onInvoiceChanged,
    this.onRemoveFromJob,
    this.onNotApplicable,
    this.onDelete,
    this.photoBuilder,
    this.jobId,
    this.busy = false,
    this.canEdit = true,
    this.canManage = true,
    this.canIncludeOnInvoice = true,
    this.showVehicle = false,
    this.compact = false,
    this.onAddFinding,
  });

  final List<Map<String, dynamic>> findings;
  final FindingAction onEdit, onAddPhotos, onAddToJob, onResolve, onReopen;
  final FindingAction? onRemoveFromJob, onDelete;
  final Future<void> Function(Map<String,dynamic>,String)? onNotApplicable;
  final Future<void> Function(Map<String, dynamic>, bool) onInvoiceChanged;
  final Widget Function(Map<String, dynamic>, Map<String, dynamic>)?
  photoBuilder;
  final String? jobId;
  final bool busy, canEdit, canManage, canIncludeOnInvoice, showVehicle;
  final bool compact;
  final VoidCallback? onAddFinding;

  static List<Map<String, dynamic>> unique(List<Map<String, dynamic>> rows) => {
    for (final row in rows)
      if ((row['id']?.toString() ?? '').isNotEmpty) row['id'].toString(): row,
  }.values.toList();

  static String _actionState(Map<String, dynamic> finding) =>
      switch (finding['status']?.toString()) {
        'not_applicable' => 'Not Applicable',
        'resolved' => 'Resolved',
        'in_job' => 'In Job',
        _ => 'Open',
      };

  static String statusLabel(Map<String,dynamic> finding)=>switch(finding['status']) {
    'resolved' || 'in_job'=>'Resolved', 'not_applicable'=>'Not Applicable', _=>'Unresolved'};

  static Future<({String status, String note})?> showStatusPicker(
    BuildContext context,
    String current,
  ) {
    var selected = current;
    var note = '';
    return showDialog<({String status, String note})>(
      context: context,
      builder: (dialog) => Theme(
        data: moduleModalTheme(Theme.of(dialog), BriskersColors.vehicles),
        child: StatefulBuilder(builder: (context, update) => AlertDialog(
        title: const Text('Finding status'),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: current,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Status'),
              items: const ['Unresolved', 'Resolved', 'Not Applicable']
                  .map((s) => DropdownMenuItem(
                    value: s,
                    child: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis),
                  )).toList(),
              onChanged: (value) { if (value != null) update(() => selected = value); },
            ),
            if (selected == 'Not Applicable' && current != selected)
              TextField(
                textCapitalization: TextCapitalization.sentences,
                inputFormatters: const [FirstLetterCapitalizationFormatter()],
                onChanged: (value) => note = value,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Optional note',
                  hintText: 'Water pump replaced at another shop',
                ),
              ),
          ],
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: current == selected ? null
              : () => Navigator.pop(dialog, (status: selected, note: note)),
            child: const Text('Save')),
        ],
      ))),
    );
  }

  Future<void> _chooseStatus(BuildContext context, Map<String, dynamic> finding) async {
    final choice = await showStatusPicker(context, statusLabel(finding));
    if (choice == null || !context.mounted) return;
    switch (choice.status) {
      case 'Not Applicable':
        await onNotApplicable?.call(finding, choice.note);
      case 'Resolved':
        await onAddToJob(finding);
      case 'Unresolved':
        if (finding['status'] == 'in_job' && onRemoveFromJob != null) {
          await onRemoveFromJob!(finding);
        } else {
          await onReopen(finding);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = unique(findings);
    final open = rows.where((row) => _actionState(row) == 'Open').toList();
    final inJob = rows.where((row) => _actionState(row) == 'In Job').toList();
    final resolved = rows
        .where((row) => _actionState(row) == 'Resolved')
        .toList();
    final notApplicable=rows.where((row)=>row['status']=='not_applicable').toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(spacing: 6, runSpacing: 4, children: [
                Chip(
                  avatar: const Icon(Icons.warning_amber_rounded, size: 16),
                  backgroundColor: const Color(0xFFFFF0DE),
                  label: Text('Unresolved ${open.length}'),
                ),
                Chip(
                  backgroundColor: const Color(0xFFEDF7F0),
                  label: Text('Resolved ${inJob.length + resolved.length}'),
                ),
              ]),
              if (onAddFinding != null)
                TextButton.icon(
                  onPressed: busy ? null : onAddFinding,
                  style: TextButton.styleFrom(foregroundColor: BriskersColors.customersPage),
                  icon: const Icon(Icons.add),
                  label: const Text('Add finding'),
                ),
            ],
          )
        else
          Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            'Unresolved ${open.length} • Resolved ${inJob.length+resolved.length}${notApplicable.isEmpty?'':' • Not Applicable ${notApplicable.length}'}',
            key: const ValueKey('vehicle-findings-counts'),
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        if (open.isEmpty && (!compact || rows.isEmpty))
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No unresolved findings for this vehicle.'),
          ),
        for (final row in [...open, ...inJob])
          _maybeCollapsedRow(context, row,
              collapsed: open.length + inJob.length > 1),
        if (notApplicable.isNotEmpty)
          ExpansionTile(
            title: Text('${notApplicable.length} Not Applicable'),
            children: [
              for (final row in notApplicable)
                compact ? _compactCard(context, row) : _row(context, row),
            ],
          ),
        if (resolved.isNotEmpty)
          ExpansionTile(
            key: const ValueKey('vehicle-findings-resolved'),
            title: Text(
              '${resolved.length} resolved finding${resolved.length == 1 ? '' : 's'}',
            ),
            leading: const Icon(
              Icons.check_circle_outline,
              color: Colors.green,
            ),
            children: [for (final row in resolved)
              _maybeCollapsedRow(context, row,
                  collapsed: resolved.length > 1)],
          ),
      ],
    );
  }

  // Keep a single issue readable, but prevent multiple long photo-rich
  // findings from pushing unrelated issues off-screen. Expanding a summary
  // never invokes an edit/resolve action or changes the underlying finding.
  Widget _maybeCollapsedRow(
    BuildContext context,
    Map<String, dynamic> finding, {
    required bool collapsed,
  }) {
    if (compact) return _compactCard(context, finding);
    if (!collapsed) return _row(context, finding);
    final id = finding['id']?.toString() ?? '';
    final status = _actionState(finding);
    final description = finding['body']?.toString().trim() ?? '';
    return ExpansionTile(
      key: ValueKey('finding-collapsed-$id'),
      initiallyExpanded: false,
      title: Text(description.isEmpty ? 'Vehicle finding' : description,
        maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(statusLabel(finding)),
      leading: Icon(status == 'Resolved' ? Icons.check_circle_outline
          : status == 'In Job' ? Icons.handyman_outlined
          : Icons.warning_amber_rounded),
      children: [_row(context, finding)],
    );
  }

  Widget _compactCard(BuildContext context, Map<String, dynamic> finding) {
    final status = _actionState(finding);
    final color = switch (status) {
      'Resolved' => BriskersColors.tabGreen,
      'In Job' => BriskersColors.appointments,
      'Not Applicable' => BriskersColors.tabGray,
      _ => BriskersColors.customersPage,
    };
    final vehicle = finding['_vehicle_label']?.toString().trim() ?? '';
    final media = (finding['attachments'] as List? ?? const []).whereType<Map>().length;
    return Card(
      key: ValueKey('compact-finding-${finding['id']}'),
      color: Theme.of(context).colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: DecoratedBox(
        decoration: BoxDecoration(border: BorderDirectional(
          start: BorderSide(color: color, width: 4),
        )),
        child: ExpansionTile(
          key: PageStorageKey('compact-finding-toggle-${finding['id']}'),
          shape: const Border(),
          tilePadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 4),
          leading: CircleAvatar(
            backgroundColor: color.withValues(alpha: .1),
            foregroundColor: color,
            child: Icon(status == 'Open' ? Icons.warning_amber_rounded :
                status == 'Not Applicable' ? Icons.remove_circle_outline :
                Icons.check_circle_outline),
          ),
          title: Text(
            finding['body']?.toString() ?? '',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text([
            statusLabel(finding),
            if (showVehicle && vehicle.isNotEmpty) vehicle,
            if (media > 0) '$media attachment${media == 1 ? '' : 's'}',
          ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
          children: [_row(context, finding)],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> finding) {
    final id = finding['id'].toString();
    final status = _actionState(finding);
    final conflict = finding['sync_state'] == 'conflict';
    final enabled = !busy && !conflict;
    final repairJobId = finding['repair_job_id']?.toString() ?? '';
    final inThisJob = jobId == null || jobId == repairJobId;
    final attachments = (finding['attachments'] as List? ?? const [])
        .whereType<Map>()
        .map((raw) => Map<String, dynamic>.from(raw))
        .toList();
    final color = status == 'Resolved'
        ? Colors.green
        : status == 'In Job'
        ? Colors.blue
        : status == 'Not Applicable' ? Colors.grey : Colors.deepOrange;
    final dateOrJob = status == 'In Job'
        ? finding['repair_job_number']?.toString() ?? ''
        : finding['resolved_job_number']?.toString() ?? '';
    final body = finding['body']?.toString() ?? '';
    final canDelete = onDelete != null && finding['can_delete'] == true &&
        !id.startsWith('local-finding-') && finding['row_version'] != null;
    final addToJob = canManage && status == 'Open';
    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(15, 0, 13, 13),
        child: Column(
          key: ValueKey('vehicle-finding-$id'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(),
            if (body.length > 80) Padding(
              padding: const EdgeInsets.only(bottom: 8), child: Text(body),
            ),
            if (dateOrJob.isNotEmpty) Text('Job $dateOrJob'),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (canManage && onNotApplicable != null)
                  ActionChip(
                    key: ValueKey('finding-status-$id'),
                    avatar: const Icon(Icons.arrow_drop_down, size: 18),
                    label: Text(statusLabel(finding)),
                    onPressed: enabled ? () => _chooseStatus(context, finding) : null,
                    tooltip: 'Change status',
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canEdit && finding['can_edit'] != false)
                      TextButton.icon(
                        onPressed: enabled ? () => onEdit(finding) : null,
                        icon: const Icon(Icons.edit_outlined, size: 17),
                        label: const Text('Edit'),
                      ),
                    if (canDelete)
                      PopupMenuButton<String>(
                        enabled: enabled,
                        tooltip: 'More finding actions',
                        onSelected: (_) => onDelete!(finding),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'delete', child: Text('Delete finding')),
                        ],
                      ),
                  ],
                ),
              ],
            ),
            if (conflict) const Text('This finding has a sync conflict.'),
            if (attachments.isNotEmpty && photoBuilder != null)
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final photo in attachments) photoBuilder!(finding, photo),
              ]),
            if (canEdit)
              OutlinedButton.icon(
                onPressed: enabled ? () => onAddPhotos(finding) : null,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: const Text('Add photos or video'),
                style: OutlinedButton.styleFrom(alignment: AlignmentDirectional.centerStart),
              ),
            if (canIncludeOnInvoice && status != 'Not Applicable')
              _invoiceFlag(finding, enabled, compact: true),
            if (addToJob)
              FilledButton.icon(
                key: ValueKey('finding-add-job-$id'),
                onPressed: enabled ? () => onAddToJob(finding) : null,
                icon: const Icon(Icons.add),
                label: const Text('Add to Job'),
                style: FilledButton.styleFrom(backgroundColor: BriskersColors.customersPage),
              ),
            if (canManage && status == 'In Job' && inThisJob && onRemoveFromJob != null)
              TextButton(
                onPressed: enabled ? () => onRemoveFromJob!(finding) : null,
                child: const Text('Remove from Job'),
              ),
          ],
        ),
      );
    }
    return Container(
      key: ValueKey('vehicle-finding-$id'),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                status == 'Resolved'
                    ? Icons.check_circle_outline
                    : status == 'In Job'
                    ? Icons.handyman_outlined
                    : status == 'Not Applicable' ? Icons.remove_circle_outline : Icons.warning_amber_rounded,
                color: color,
                size: 21,
              ),
              const SizedBox(width: 8),
              Text(
                status == 'In Job' && jobId!=null && inThisJob ? 'Resolved on this job' : statusLabel(finding),
                style: TextStyle(color: color, fontWeight: FontWeight.w700),
              ),
              if (status == 'In Job' &&
                  (finding['repair_job_number']?.toString() ?? '').isNotEmpty)
                Text(' • ${finding['repair_job_number']}'),
              if (status == 'Resolved' &&
                  (finding['resolved_job_number']?.toString() ?? '').isNotEmpty)
                Text(' • Job ${finding['resolved_job_number']}'),

            ],
          ),
          const SizedBox(height: 7),
          Text(
            finding['body']?.toString() ?? '',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          if (showVehicle &&
              (finding['_vehicle_label']?.toString() ?? '').isNotEmpty)
            Text(finding['_vehicle_label'].toString()),
          if (attachments.isNotEmpty && photoBuilder != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final photo in attachments) photoBuilder!(finding, photo),
              ],
            ),
          ],
          Wrap(
            spacing: 4,
            children: [
              if (canEdit && finding['can_edit'] != false)
                TextButton.icon(
                  onPressed: enabled ? () => onEdit(finding) : null,
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Edit'),
                ),
              if (canEdit)
                TextButton.icon(
                  onPressed: enabled ? () => onAddPhotos(finding) : null,
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: const Text('Add photos or video'),
                ),
              if (onDelete != null &&
                  finding['can_delete'] == true &&
                  !id.startsWith('local-finding-') &&
                  finding['row_version'] != null)
                TextButton.icon(
                  onPressed: enabled ? () => onDelete!(finding) : null,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete'),
                ),
            ],
          ),
          if (canManage && status == 'Open')
            OutlinedButton.icon(
              key: ValueKey('finding-add-job-$id'),
              onPressed: enabled ? () => onAddToJob(finding) : null,
              icon: const Icon(Icons.playlist_add),
              label: const Text('Add to Job'),
            ),
          if (canManage &&
              status == 'In Job' &&
              inThisJob &&
              onRemoveFromJob != null)
            TextButton(
              onPressed: enabled ? () => onRemoveFromJob!(finding) : null,
              child: const Text('Remove from Job'),
            ),
          if (canManage && onNotApplicable != null)
            TextButton.icon(
              key: ValueKey('finding-status-$id'),
              onPressed: enabled ? () => _chooseStatus(context, finding) : null,
              icon: const Icon(Icons.tune),
              label: const Text('Change status'),
            ),
          if (canIncludeOnInvoice && status!='Not Applicable')
            _invoiceFlag(finding, enabled),
          if (canManage && onNotApplicable == null && status != 'In Job' && status != 'Open')
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: ValueKey('finding-resolve-$id'),
                onPressed: enabled
                    ? () => (status == 'Resolved' || status=='Not Applicable')
                          ? onReopen(finding)
                          : onResolve(finding)
                    : null,
                icon: Icon(
                  (status == 'Resolved' || status=='Not Applicable')
                      ? Icons.replay_outlined
                      : Icons.check_circle_outline,
                ),
                label: const Text('Reopen'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _invoiceFlag(Map<String, dynamic> finding, bool enabled, {bool compact = false}) {
    final include = finding['include_on_invoice'] == true;
    return CheckboxListTile(
      key: ValueKey("finding-invoice-${finding['id']}"),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: const Text('Include in Invoice Notes'),
      subtitle: include && (finding['repair_job_id'] ?? finding['found_job_id']) == null
          ? Text(compact
              ? 'Applies when this finding is added to a job.'
              : 'Selection saved. Add to Job to include it on that Job’s invoice.')
          : null,
      value: include,
      onChanged: enabled ? (value) => onInvoiceChanged(finding, value == true) : null,
    );
  }
}
