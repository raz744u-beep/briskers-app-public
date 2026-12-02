import 'job_task_bulk_completion.dart';
import 'local_invoice_task_store.dart';
import 'local_payroll_repository.dart';

typedef UnfinishedJobTask = ({
  String id,
  String name,
  String mechanics,
  bool inProgress,
});

class JobCompletionReview {
  const JobCompletionReview(this.tasks, this.plan, this.canFinishAll);

  final List<UnfinishedJobTask> tasks;
  final JobTaskCompletionPlan plan;
  final bool canFinishAll;

  static Future<JobCompletionReview> load(
    LocalPayrollRepository repository,
    String job,
  ) async {
    await repository.recoverJobAssignments(job);
    final work = await repository.work(job: job);
    final sources = await repository.tasks(jobs: {job});
    final byTask = <String, List<Map<String, dynamic>>>{};
    for (final row in work) {
      if (row['source_active'] == 0 ||
          row['archived_labor'] == 1 ||
          row['duplicate_of_task_id'] != null) {
        continue;
      }
      (byTask[row['task_id'] as String] ??= []).add(row);
    }

    final plan = JobTaskCompletionPlan.fromRows(
      job,
      work,
      const [],
      DateTime.now(),
      serviceOnly: true,
    );
    final eligible = plan.labor.map((row) => row['id']).toSet();
    final tasks = <UnfinishedJobTask>[];
    var canFinishAll = true;
    for (final source in sources) {
      if (source['source_active'] == 0 ||
          source['duplicate_of_task_id'] != null ||
          (source['source_kind'] == 'invoice' &&
              !byTask.containsKey(source['id']) &&
              !LocalInvoiceTaskStore.currentPayrollDate(
                source['invoice_date'],
              ))) {
        continue;
      }
      final id = source['id'] as String;
      final allocations = byTask[id] ?? const <Map<String, dynamic>>[];
      final unfinished = allocations.where((row) => row['state'] != 'Done');
      if (allocations.isNotEmpty && unfinished.isEmpty) continue;
      canFinishAll =
          canFinishAll &&
          unfinished.isNotEmpty &&
          unfinished.every(
            (row) =>
                eligible.contains(row['id']) &&
                (row['can_finish_paid_progress'] == true ||
                    (row['estimated_minutes'] as int? ?? 0) > 0),
          );
      final mechanics = allocations
          .map((row) => row['employee_name']?.toString().trim() ?? '')
          .where((name) => name.isNotEmpty)
          .toSet();
      tasks.add((
        id: id,
        name: (source['task_name'] ?? source['description'] ?? 'Service task')
            .toString(),
        mechanics: mechanics.isEmpty ? 'Unassigned' : mechanics.join(', '),
        inProgress: allocations.any((row) => row['state'] != 'Open'),
      ));
    }

    // Never auto-finish an allocation that was absent from the task review.
    final visible = tasks.map((task) => task.id).toSet();
    canFinishAll =
        canFinishAll &&
        plan.labor.every((row) => visible.contains(row['task_id']));
    return JobCompletionReview(tasks, plan, canFinishAll);
  }

  Future<void> complete(
    LocalPayrollRepository repository,
    Future<void> Function() saveJob,
  ) async {
    await repository.db.transaction(() async {
      final current = await load(repository, plan.job);
      if (current.plan.signature != plan.signature ||
          current.tasks.length != tasks.length ||
          current.tasks.asMap().entries.any(
            (entry) => entry.value != tasks[entry.key],
          )) {
        throw StateError(
          'Tasks changed. Review them before completing the job.',
        );
      }
      if (!current.canFinishAll) {
        throw StateError(
          'Finish or correct the listed tasks before completing the job.',
        );
      }
      if (current.tasks.isNotEmpty) {
        await JobTaskBulkCompletion(repository)
            .complete(current.plan, DateTime.now());
      }
      await saveJob();
    });
  }
}
