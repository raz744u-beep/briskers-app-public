import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../core/owner_report_models.dart';
import '../../widgets/briskers_dialog.dart';

class ProjectedNetIncomeDialog extends StatelessWidget {
  const ProjectedNetIncomeDialog({
    super.key,
    required this.data,
    required this.money,
    required this.onJob,
    required this.onInvoice,
  });

  final OwnerReportData data;
  final String Function(int?) money;
  final ValueChanged<ReportRow> onJob;
  final ValueChanged<ReportRow> onInvoice;

  static const _ink = Color(0xFF06736E);
  static const _reviewInk = Color(0xFF8B4E04);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final forecast = data.openJobForecast;
    final included = <ReportJobFigure>[];
    final review = <ReportJobFigure>[];
    for (final job in data.openJobs) {
      final figure = data.jobFigure(job, projected: true);
      (figure.profit == null ? review : included).add(figure);
    }
    final figures = [...included, ...review];
    final accent = colors.brightness == Brightness.dark
        ? const Color(0xFF83D8CB)
        : _ink;
    final warning = colors.brightness == Brightness.dark
        ? const Color(0xFFFFD591)
        : _reviewInk;
    void close() => Navigator.of(context).pop();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      clipBehavior: Clip.antiAlias,
      backgroundColor: colors.brightness == Brightness.dark
          ? colors.surface
          : const Color(0xFFF3F7FC),
      surfaceTintColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 730),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              decoration: const BoxDecoration(
                gradient: BriskersColors.blueHeader,
              ),
              padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 6, 6),
              child: Row(
                children: [
                  const Icon(Icons.trending_up, color: Colors.white),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Projected Net Income',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close Projected Net Income',
                    onPressed: close,
                    icon: const Icon(Icons.close, color: Colors.white),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                key: const ValueKey('projected-income-breakdown'),
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                shrinkWrap: true,
                itemCount: figures.length + 2,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return _summary(context, forecast, accent);
                  }
                  if (index == figures.length + 1) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
                      child: Text(
                        'Unrecorded costs and unallocated shop overhead are excluded.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  }
                  final figure = figures[index - 1];
                  return _jobCard(context, figure, accent, warning);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 2, 12, 10),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton(
                  style: BriskersDialog.cancelStyle.copyWith(
                    foregroundColor: WidgetStatePropertyAll(colors.onSurface),
                  ),
                  onPressed: close,
                  child: const Text('Close'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summary(
    BuildContext context,
    ({int total, int included, int? subtotal}) forecast,
    Color accent,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(accent.withValues(alpha: .09), colors.surface),
        border: Border.all(color: accent.withValues(alpha: .22)),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Current open jobs',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  forecast.total == 0
                      ? 'No open jobs.'
                      : '${forecast.included} of ${forecast.total} open jobs included',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              money(forecast.subtotal),
              textAlign: TextAlign.end,
              style: theme.textTheme.headlineSmall?.copyWith(
                color: accent,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _jobCard(
    BuildContext context,
    ReportJobFigure figure,
    Color accent,
    Color warning,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profit = figure.profit;
    final needsReview = profit == null;
    final color = needsReview ? warning : accent;
    final job = figure.job;
    final label = [
      job['job_number']?.toString() ?? 'Job',
      job['customer_name']?.toString() ?? job['title']?.toString() ?? '',
    ].where((part) => part.isNotEmpty).join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: needsReview
          ? Color.alphaBlend(warning.withValues(alpha: .09), colors.surface)
          : colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: needsReview ? 0 : 1,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13),
        side: BorderSide(color: color.withValues(alpha: .21)),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: color, width: 4)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (needsReview) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.warning_amber_rounded, size: 18, color: warning),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        figure.sales != null && figure.expenses != null
                            ? 'Labor costs need review'
                            : 'Sales or costs need review',
                        style: TextStyle(
                          color: warning,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const Text('This job is excluded from the projection.'),
                const SizedBox(height: 4),
              ],
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => onJob(job),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          label,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (profit != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            money(profit),
                            textAlign: TextAlign.end,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: profit < 0 ? colors.error : accent,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            'Projected net',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              for (final issue in figure.issues)
                Text(issue, style: theme.textTheme.bodySmall),
              if (figure.invoices.isEmpty)
                Text(
                  'No saved invoice for this job.',
                  style: theme.textTheme.bodySmall,
                ),
              for (final invoice in figure.invoices)
                _invoiceLink(context, figure, invoice),
              const Divider(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _amount(context, 'Sales', figure.sales),
                  _amount(context, 'Expenses', figure.expenses),
                  _amount(context, 'Assigned labor', figure.labor),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _invoiceLink(
    BuildContext context,
    ReportJobFigure figure,
    ReportRow invoice,
  ) {
    final theme = Theme.of(context);
    final color = theme.brightness == Brightness.dark
        ? const Color(0xFFA1DCAB)
        : BriskersColors.invoices;
    final number = invoice['document_number']?.toString().trim() ?? '';
    final issues = figure.invoiceIssues[invoice['id']];
    return InkWell(
      onTap: () => onInvoice(invoice),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.receipt_long_outlined, size: 17, color: color),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    number.isEmpty ? 'Open invoice' : 'Invoice #$number',
                    style: TextStyle(
                      color: color,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.underline,
                      decorationColor: color,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, size: 16, color: color),
              ],
            ),
            if (issues != null)
              for (final issue in issues)
                Text(issue, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _amount(BuildContext context, String title, int? amount) {
    final theme = Theme.of(context);
    return Expanded(
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.bodySmall),
            Text(
              money(amount),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }
}
