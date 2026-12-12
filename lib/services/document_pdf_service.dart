import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/formatters.dart';
import '../core/mileage_workflow.dart';
import '../core/repair_group.dart';
import '../core/warranty_payment_amounts.dart';
import '../core/invoice_warranty_pdf_projection.dart';

class DocumentPdfService {
  const DocumentPdfService._();

  /// Amounts shown on an invoice. Entered-but-unfinalized payments are
  /// separate from confirmed paid amounts and are subtracted exactly once.
  /// This mirrors the balance calculation on JobDocumentScreen.
  static Map<String, num> invoicePaymentAmounts(Map<String, dynamic> detail) {
    num nonNegative(Object? raw) {
      final value = num.tryParse(raw?.toString() ?? '') ?? 0;
      return value.isFinite && value > 0 ? value : 0;
    }

    final total = nonNegative(detail['total_amount']);
    final paid = nonNegative(detail['paid_amount']);
    final pending = nonNegative(detail['pending_payment']);
    final difference = total - paid - pending;
    return <String, num>{
      'total': total,
      'paid': paid,
      'pending': pending,
      'remaining': difference > 0 ? difference : 0,
    };
  }

  /// Presentation-only payment rows for invoice PDFs.
  /// Use an ASCII separator because PDF Helvetica lacks em dash support. The aggregate amounts
  /// remain authoritative; never double-count or label pending as finalized.
  /// If a stale/offline detail lacks a complete payment breakdown, preserve
  /// the correct totals rather than guessing payment methods.
  static List<Map<String, dynamic>> invoicePaymentLines(
    Map<String, dynamic> detail,
  ) {
    final amounts = invoicePaymentAmounts(detail);
    int cents(num value) => (value * 100).round();
    final paidCents = cents(amounts['paid'] ?? 0);
    final pendingCents = cents(amounts['pending'] ?? 0);

    final rows = <Map<String, dynamic>>[];
    var matchedPaid = 0;
    var matchedPending = 0;
    final rawPayments = detail['payments'];
    if (rawPayments is List) {
      for (final raw in rawPayments) {
        if (raw is! Map) continue;
        final payment = Map<String, dynamic>.from(raw);
        final state =
            payment['state']?.toString().trim().toLowerCase() ?? '';
        if (const {
          'void',
          'voided',
          'cancelled',
          'canceled',
          'reversed',
          'deleted',
          'failed',
        }.contains(state)) {
          continue;
        }
        final amount = num.tryParse(payment['amount']?.toString() ?? '');
        if (amount == null || !amount.isFinite || amount <= 0) continue;
        final amountCents = cents(amount);
        if (amountCents <= 0) continue;

        final pending = state == 'pending';
        final method =
            payment['payment_method_name']?.toString().trim() ?? '';
        final displayMethod =
            method.isEmpty ? 'Method not recorded' : method;
        rows.add({
          'label':
              'Payment - $displayMethod',
          'amount': amountCents / 100,
          'pending': pending,
        });
        if (pending) {
          matchedPending += amountCents;
        } else {
          matchedPaid += amountCents;
        }
      }
    }

    if (matchedPaid == paidCents && matchedPending == pendingCents) {
      return rows;
    }

    // Incomplete/old payment detail: do not invent card/check information,
    // apply some entries twice, or misstate the invoice balance.
    return [
      if (paidCents > 0)
        {
          'label': 'Payment - Method not recorded',
          'amount': paidCents / 100,
          'pending': false,
        },
      if (pendingCents > 0)
        {
          'label': 'Payment - Method not recorded',
          'amount': pendingCents / 100,
          'pending': true,
        },
    ];
  }

  static String _money(Object? raw) {
    final value = num.tryParse(raw?.toString() ?? '') ?? 0;
    return '\u0024${value.toStringAsFixed(2)}';
  }

  static String _quantity(Object? raw) {
    final value = num.tryParse(raw?.toString() ?? '') ?? 0;
    if (value == value.roundToDouble()) return value.toInt().toString();
    var text = value.toStringAsFixed(2);
    while (text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    return text;
  }

  /// The PDF display suffix is not part of the stored quantity or price.
  /// Catalog units win over generic item defaults.
  static String pdfLineQuantity(Map<String, dynamic> line) {
    final qty = _quantity(line['quantity']);
    final numericQuantity = num.tryParse(line['quantity']?.toString() ?? '');
    final singular = numericQuantity == 1;

    if (line['line_kind']?.toString() == 'labor') {
      return '$qty ${singular ? 'hr' : 'hrs'}';
    }

    final raw = line['pricing_unit']?.toString().trim() ?? '';
    final normalized = raw.toLowerCase();
    String unit = raw;
    if (const {'pc', 'pc.', 'pcs', 'pcs.', 'piece', 'pieces'}
        .contains(normalized) ||
        (raw.isEmpty && line['line_kind']?.toString() == 'item')) {
      unit = singular ? 'pc' : 'pcs';
    } else if (const {'hr', 'hr.', 'hrs', 'hrs.', 'hour', 'hours'}
        .contains(normalized)) {
      unit = singular ? 'hr' : 'hrs';
    }
    return unit.isEmpty ? qty : '$qty $unit';
  }

  static String _address(Object? raw) {
    if (raw == null) return '';
    if (raw is String) return raw.trim();
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      final formatted = map['formatted']?.toString().trim() ?? '';
      if (formatted.isNotEmpty) return formatted;

      final street = <String>[
        map['line1']?.toString().trim() ?? '',
        map['line2']?.toString().trim() ?? '',
      ].where((value) => value.isNotEmpty).join(' ');

      final cityStateZip = <String>[
        map['city']?.toString().trim() ?? '',
        <String>[
          map['state']?.toString().trim() ?? '',
          map['postal_code']?.toString().trim() ??
              map['zip']?.toString().trim() ??
              '',
        ].where((value) => value.isNotEmpty).join(' '),
      ].where((value) => value.isNotEmpty).join(', ');

      return <String>[
        if (street.isNotEmpty) street,
        if (cityStateZip.isNotEmpty) cityStateZip,
      ].join('\n');
    }
    return raw.toString().trim();
  }

  static String _date(Object? raw) {
    final text = raw?.toString().trim() ?? '';
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return text;
    final month = parsed.month.toString().padLeft(2, '0');
    final day = parsed.day.toString().padLeft(2, '0');
    return '$month/$day/${parsed.year}';
  }

  static String _displayNumber(String kind, String raw) {
    var number = raw.trim();
    if (kind == 'INVOICE') {
      final upper = number.toUpperCase();
      if (upper.startsWith('I-')) {
        number = number.substring(2);
      } else if (upper.startsWith('I') && number.length > 1) {
        number = number.substring(1);
        if (number.startsWith('-')) number = number.substring(1);
      }
    }
    return number;
  }

  static String _taxLabel(List<Map<String, dynamic>> lines) {
    final rates = lines
        .map((line) => num.tryParse(line['tax_rate']?.toString() ?? '') ?? 0)
        .where((rate) => rate > 0)
        .toSet();

    if (rates.length != 1) return 'Sales Tax';

    var percent = (rates.single * 100).toStringAsFixed(3);
    while (percent.contains('.') && percent.endsWith('0')) {
      percent = percent.substring(0, percent.length - 1);
    }
    if (percent.endsWith('.')) percent = percent.substring(0, percent.length - 1);
    return 'Sales Tax ($percent%)';
  }

  static Future<pw.MemoryImage?> _monochromeLogo() async {
    try {
      final data = await rootBundle.load('assets/briskers_header_logo.png');
      final source = img.decodeImage(data.buffer.asUint8List());
      if (source == null) return null;

      final monochrome = img.grayscale(source);
      for (final pixel in monochrome) {
        final value = pixel.r < 190 ? 0 : 255;
        pixel
          ..r = value
          ..g = value
          ..b = value;
      }

      return pw.MemoryImage(
        Uint8List.fromList(img.encodePng(monochrome)),
      );
    } catch (_) {
      return null;
    }
  }

  /// Estimates carry their permanent customer-facing number even offline.
  /// An unnumbered invoice keeps the existing draft presentation.
  static String _receiptNumber(Map<String, dynamic> detail) {
    final permanent = detail['document_number']?.toString().trim() ?? '';
    if (permanent.isNotEmpty) return permanent;
    final id = detail['id']?.toString() ?? '';
    if (id.startsWith('local-invoice-')) {
      return 'Pending sync';
    }
    return '';
  }

  static String fileName(Map<String, dynamic> detail) {
    final kind =
        detail['kind']?.toString() == 'estimate' ? 'Estimate' : 'Invoice';
    final number = _receiptNumber(detail);
    return number.isEmpty ? 'Briskers-$kind.pdf' : 'Briskers-$kind-$number.pdf';
  }

  static Future<Uint8List> build(
    Map<String, dynamic> detail, {
    List<RepairGroup> repairGroups = const [],
  }) async {
    detail = InvoiceWarrantyPdfProjection.apply(detail);
    final doc = pw.Document();
    final logo = await _monochromeLogo();

    final allLines = List<dynamic>.from(detail['lines'] ?? const [])
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final laborLines = allLines
        .where((line) => line['line_kind']?.toString() == 'labor')
        .toList();
    final itemLines = allLines
        .where((line) => line['line_kind']?.toString() != 'labor')
        .toList();

    final kind =
        detail['kind']?.toString() == 'estimate' ? 'ESTIMATE' : 'INVOICE';
    final groupedEstimate =
        kind == 'ESTIMATE' && repairGroups.any((group) => !group.isOther);
    final generalCharges = groupedEstimate
        ? allLines.where(RepairGroup.isGeneralCharge).toList()
        : const <Map<String, dynamic>>[];
    final kindTitle = kind == 'INVOICE' ? 'Invoice' : 'Estimate';
    final invoicePayments =
        kind == 'INVOICE' ? invoicePaymentAmounts(detail) : null;
    final paymentRows = kind == 'INVOICE'
        ? invoicePaymentLines(detail)
        : <Map<String, dynamic>>[];
    final rawDocumentNumber = _receiptNumber(detail);
    final documentNumber = _displayNumber(kind, rawDocumentNumber);

    final shopName = detail['shop_name']?.toString().trim() ?? 'Briskers';
    final shopAddress = _address(detail['shop_address']);
    final shopPhone = formatUsPhone(detail['shop_phone']?.toString());
    final shopEmail = detail['shop_email']?.toString().trim() ?? '';

    final customer = detail['customer_name']?.toString().trim() ?? '';
    final customerAddress = _address(detail['customer_address']);
    final customerPhone = formatUsPhone(detail['customer_phone']?.toString());
    final customerEmail = detail['customer_email']?.toString().trim() ?? '';

    final vehicle = detail['vehicle']?.toString().trim() ?? '';
    final vin = detail['vehicle_vin']?.toString().trim() ?? '';
    final odometerRows = MileageWorkflow.printableReadings(detail);
    final odometerLines = [
      for (final entry in odometerRows)
        pw.Text(
          '${entry.$1}: ${_quantity(entry.$2)}',
          style: const pw.TextStyle(fontSize: 9),
        ),
    ];
    final color = detail['vehicle_color']?.toString().trim() ?? '';
    final plate = detail['vehicle_license_plate']?.toString().trim() ?? '';
    final plateState = detail['vehicle_license_state']?.toString().trim() ?? '';

    final jobNumber = detail['job_number']?.toString().trim() ?? '';
    final numberedJob = jobNumber.isNotEmpty &&
        jobNumber.toLowerCase() != 'pending sync' &&
        !jobNumber.startsWith('local-');
    final paymentTerms =
        detail['payment_terms']?.toString().trim() ?? 'Due on receipt';
    final claimNumber = detail['claim_number']?.toString().trim() ?? '';
    final authorizationNumber =
        detail['authorization_number']?.toString().trim() ?? '';
    final warrantyMessage =
        detail['warranty_message']?.toString().trim() ?? '';
    final extendedWarranty = detail['extended_warranty'] == true;
    final warrantyCompany =
        detail['warranty_company_name']?.toString().trim() ?? '';
    final warrantyApproved =
        num.tryParse(detail['approved_amount']?.toString() ?? '') ?? 0;
    final warrantyReceipt = WarrantyPaymentAmounts.receipt(detail,
      List<dynamic>.from(detail['payments'] ?? const []).whereType<Map>()
        .map((raw) => Map<String, dynamic>.from(raw)));
    final warrantyTerminal = warrantyReceipt == null
      ? (num.tryParse(detail['terminal_amount']?.toString() ?? '') ?? 0)
      : (num.tryParse(warrantyReceipt['amount']?.toString() ?? '') ?? 0);
    final warrantyProcessorFee =
        num.tryParse(detail['processor_fee']?.toString() ?? '') ?? 0;
    final warrantyBreakdown = WarrantyPaymentAmounts.fromReceipt(
      gross: warrantyTerminal, processorFee: warrantyProcessorFee);
    final customerAllocation = WarrantyPaymentAllocation.fromWarranty(
      invoiceTotal: detail['total_amount'], warranty: detail);
    final disclaimers = List<dynamic>.from(
      detail['disclaimers'] ?? const [],
    ).map((raw) => Map<String, dynamic>.from(raw as Map)).toList();
    final signatureBytes = detail['signature_bytes'];
    final signatureCurrent = detail['signature_current'] == true;
    final signerName = detail['signer_name']?.toString().trim() ?? '';
    final signedAtRaw = detail['signed_at']?.toString() ?? '';
    final signedAt = DateTime.tryParse(signedAtRaw);
    final showSignature =
        signatureCurrent && signatureBytes is Uint8List;
    final memo = detail['memo']?.toString().trim() ?? '';

    final findingNotes = (detail['finding_notes'] as List? ?? const [])
        .whereType<Map>().where((f) => (f['body']?.toString().trim() ?? '').isNotEmpty).toList();
    final notes = <String>[
      if (memo.isNotEmpty) memo,
      ...findingNotes.where((f)=>f['invoice_resolution']==null)
          .map((f)=>f['body'].toString().trim()),
      if (findingNotes.any((f)=>f['invoice_resolution']=='resolved_on_job'))
        'Resolved on this job',
      ...findingNotes.where((f)=>f['invoice_resolution']=='resolved_on_job')
          .map((f)=>f['body'].toString().trim()),
      if (findingNotes.any((f)=>f['invoice_resolution']=='unresolved'))
        'Unresolved findings',
      ...findingNotes.where((f)=>f['invoice_resolution']=='unresolved')
          .map((f)=>f['body'].toString().trim()),
    ];

    final subtotal =
        num.tryParse(detail['net_amount']?.toString() ?? '') ??
            allLines.fold<num>(
              0,
              (sum, line) =>
                  sum +
                  (num.tryParse(line['net_amount']?.toString() ?? '') ?? 0),
            );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.fromLTRB(24, 24, 24, 24),
        build: (context) => [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                flex: 5,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logo != null)
                      pw.SizedBox(
                        width: 138,
                        height: 42,
                        child: pw.Image(
                          logo,
                          fit: pw.BoxFit.contain,
                        ),
                      )
                    else
                      pw.Text(
                        shopName,
                        style: pw.TextStyle(
                          fontSize: documentNumber.startsWith('EST-') &&
                              documentNumber.length == 36 ? 9 : 18,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    pw.SizedBox(height: 5),
                    if (shopAddress.isNotEmpty)
                      pw.Text(
                        shopAddress,
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (shopPhone.isNotEmpty)
                      pw.Text(
                        'Phone: $shopPhone',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (shopEmail.isNotEmpty)
                      pw.Text(
                        shopEmail,
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                  ],
                ),
              ),
              pw.SizedBox(width: 18),
              pw.Expanded(
                flex: 4,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Align(
                      alignment: pw.Alignment.centerRight,
                      child: pw.Text(
                        documentNumber.isEmpty || documentNumber == 'Pending sync'
                            ? '$kindTitle - Draft'
                            : '$kindTitle #$documentNumber',
                        style: const pw.TextStyle(
                          fontSize: 18,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    ),
                    pw.SizedBox(height: 8),
                    _metadataRow(
                      'Date',
                      _date(detail['document_date']),
                    ),
                    if (numberedJob)
                      _metadataRow('Job #', jobNumber),
                    _metadataRow(
                      'Payment Terms',
                      paymentTerms.isEmpty ? 'Due on receipt' : paymentTerms,
                    ),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 14),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _infoBox(
                  title: 'Bill To',
                  children: [
                    if (customer.isNotEmpty)
                      pw.Text(
                        customer,
                        style: const pw.TextStyle(
                          fontSize: 10.5,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    if (customerAddress.isNotEmpty)
                      pw.Text(
                        customerAddress,
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (customerPhone.isNotEmpty)
                      pw.Text(
                        'Phone: $customerPhone',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (customerEmail.isNotEmpty)
                      pw.Text(
                        'Email: $customerEmail',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                  ],
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: _infoBox(
                  title: 'Vehicle',
                  children: [
                    if (vehicle.isNotEmpty)
                      pw.Text(
                        vehicle,
                        style: const pw.TextStyle(
                          fontSize: 10.5,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    if (vin.isNotEmpty)
                      pw.Text('VIN: $vin', style: const pw.TextStyle(fontSize: 9)),
                    if (kind != 'INVOICE') ...odometerLines,
                    if (color.isNotEmpty)
                      pw.Text(
                        'Color: $color',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (plate.isNotEmpty)
                      pw.Text(
                        'License: ${plateState.isEmpty ? plate : '$plateState $plate'}',
                        style: const pw.TextStyle(fontSize: 9),
                      ),
                    if (kind == 'INVOICE') ...odometerLines,
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 12),
          if (groupedEstimate) ...[
            for (final group in repairGroups)
              if (group.lines.isNotEmpty) ...[
                _repairGroupHeading(group),
                _lineTable(group.lines, quantityHeading: 'Qty', numbered: false),
                pw.SizedBox(height: 10),
              ],
            if (generalCharges.isNotEmpty)
              _lineTable(generalCharges, quantityHeading: 'Qty', numbered: false),
          ] else ...[
            if (itemLines.isNotEmpty)
              _lineTable(itemLines, quantityHeading: 'Qty', numbered: kind == 'INVOICE'),
            if (laborLines.isNotEmpty) ...[
              if (itemLines.isNotEmpty) pw.SizedBox(height: 10),
              _laborTable(laborLines, numbered: kind == 'INVOICE'),
            ],
          ],
          pw.SizedBox(height: 12),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _claimBox(
                  claimNumber: claimNumber,
                  authorizationNumber: authorizationNumber,
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: _totalsBox(
                  subtotal: subtotal,
                  taxLabel: _taxLabel(allLines),
                  tax: detail['tax_amount'],
                  total: detail['total_amount'],
                  payments: invoicePayments,
                  paymentRows: paymentRows,
                ),
              ),
            ],
          ),
          if (extendedWarranty) ...[
            pw.SizedBox(height: 10),
            _warrantyAllocationBox(
              company: warrantyCompany,
              approved: warrantyApproved,
              terminal: warrantyTerminal,
              processorFee: customerAllocation.requiresReview ? null : warrantyProcessorFee,
              retained: warrantyReceipt == null ? null : warrantyBreakdown?.retained,
              actualReceipt: warrantyReceipt != null,
              surchargeRate:num.tryParse(detail['surcharge_rate']?.toString() ?? '') ?? 0,
              customerBase: customerAllocation.customerBase,
              claim: claimNumber, authorization: authorizationNumber,
              customerResponsibility: customerAllocation.customerTotal,
              customerAllocationNeedsReview: customerAllocation.requiresReview,
            ),
          ],
          if (warrantyMessage.isNotEmpty) ...[
            pw.SizedBox(height: 10),
            _fullWidthSection(
              'Warranty Information',
              warrantyMessage,
              minHeight: 46,
            ),
          ],
          if (disclaimers.isNotEmpty) ...[
            pw.SizedBox(height: 10),
            ...disclaimers.expand(
              (item) => [
                _fullWidthSection(
                  'Customer Acknowledgment - '
                  '${item['title']?.toString().trim() ?? 'Disclaimer'}',
                  item['body']?.toString().trim() ?? '',
                  minHeight: 42,
                ),
                pw.SizedBox(height: 8),
              ],
            ),
          ],
          if (notes.isNotEmpty)
            _fullWidthSection(
              'Notes',
              notes.join('\n'),
              minHeight: 44,
            ),
          if (showSignature) ...[
            pw.SizedBox(height: 10),
            _signatureBox(
              bytes: signatureBytes,
              signerName: signerName,
              signedAt: signedAt,
            ),
          ],
          pw.SizedBox(height: 14),
          pw.Center(
            child: pw.Text(
              'Thank you for choosing Briskers!',
              style: const pw.TextStyle(
                fontSize: 8.5,
                color: PdfColors.black,
              ),
            ),
          ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.Widget _metadataRow(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 4),
      child: pw.Row(
        children: [
          pw.SizedBox(
            width: 80,
            child: pw.Text(
              label,
              style: const pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Expanded(
            child: pw.Text(
              value,
              textAlign: pw.TextAlign.right,
              style: const pw.TextStyle(fontSize: 9),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _infoBox({
    required String title,
    required List<pw.Widget> children,
  }) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 5,
            ),
            color: PdfColors.grey200,
            child: pw.Text(
              title,
              style: const pw.TextStyle(
                fontSize: 10,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(8, 7, 8, 8),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: children.isEmpty ? [pw.SizedBox(height: 42)] : children,
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _repairGroupHeading(RepairGroup group) => pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 5),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(group.name, style: const pw.TextStyle(
          fontSize: 11,
          fontWeight: pw.FontWeight.bold,
        )),
        if (group.description.trim().isNotEmpty)
          pw.Text(group.description, style: const pw.TextStyle(fontSize: 9)),
      ],
    ),
  );

  static pw.Widget _lineTable(
    List<Map<String, dynamic>> lines, {
    required String quantityHeading,
    required bool numbered,
  }) {
    return pw.Table(
      border: pw.TableBorder.all(
        color: PdfColors.grey700,
        width: 0.75,
      ),
      columnWidths: _lineColumnWidths(numbered),
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [
            if (numbered) _headerCell('#', align: pw.TextAlign.center),
            _headerCell('Description'),
            _quantityHeadingCell(quantityHeading),
            _headerCell('Unit Price', align: pw.TextAlign.right),
            _headerCell('Amount', align: pw.TextAlign.right),
          ],
        ),
        for (var index = 0; index < lines.length; index++)
          _lineRow(lines[index], numbered ? index + 1 : null),
      ],
    );
  }

  static pw.Widget _laborTable(
    List<Map<String, dynamic>> lines, {
    required bool numbered,
  }) {
    // One bordered table keeps vertical separators continuous through the
    // labor heading and every row instead of a separate full-width banner.
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey700, width: 0.75),
      columnWidths: _lineColumnWidths(numbered),
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [
            if (numbered) _headerCell('#', align: pw.TextAlign.center),
            _headerCell('Labor'),
            _quantityHeadingCell('Qty'),
            _headerCell('Unit Price', align: pw.TextAlign.right),
            _headerCell('Amount', align: pw.TextAlign.right),
          ],
        ),
        for (var index = 0; index < lines.length; index++)
          _lineRow(lines[index], numbered ? index + 1 : null),
      ],
    );
  }

  static Map<int, pw.TableColumnWidth> _lineColumnWidths(bool numbered) => {
    if (numbered) 0: const pw.FlexColumnWidth(0.55),
    (numbered ? 1 : 0): pw.FlexColumnWidth(numbered ? 4.2 : 4.75),
    (numbered ? 2 : 1): const pw.FlexColumnWidth(1.0),
    (numbered ? 3 : 2): const pw.FlexColumnWidth(1.45),
    (numbered ? 4 : 3): const pw.FlexColumnWidth(1.55),
  };

  static pw.Widget _quantityHeadingCell(String text) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 5),
    child: pw.Row(children: [
      pw.Expanded(flex: 3, child: pw.Text(text,
        textAlign: pw.TextAlign.center,
        style: const pw.TextStyle(fontSize: 8.2,
          fontWeight: pw.FontWeight.bold))),
      pw.Expanded(flex: 2, child: pw.SizedBox()),
    ]),
  );

  /// Keep the number centered independently of a left-aligned unit label.
  /// This affects PDF presentation only, never the stored quantity or math.
  static pw.Widget _quantityCell(Map<String, dynamic> line) {
    final value = pdfLineQuantity(line);
    final split = value.indexOf(' ');
    final quantity = split < 0 ? value : value.substring(0, split);
    final unit = split < 0 ? '' : value.substring(split + 1);
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 5),
      child: pw.Row(
        children: [
          pw.Expanded(
            flex: 3,
            child: pw.Text(
              quantity,
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          ),
          pw.Expanded(
            flex: 2,
            child: pw.Text(
              unit,
              textAlign: pw.TextAlign.left,
              style: const pw.TextStyle(fontSize: 9),
            ),
          ),
        ],
      ),
    );
  }

  static pw.TableRow _lineRow(
    Map<String, dynamic> line,
    int? index,
  ) {
    final name = line['name']?.toString().trim() ?? '';
    final description = line['description']?.toString().trim() ?? '';
    final display = <String>[
      if (name.isNotEmpty) name,
      if (description.isNotEmpty) description,
    ].join(' - ');

    return pw.TableRow(
      children: [
        if (index != null) _bodyCell(index.toString(), align: pw.TextAlign.center),
        _bodyCell(display),
        _quantityCell(line),
        _bodyCell(_money(line['unit_price']), align: pw.TextAlign.right),
        _bodyCell(_money(line['net_amount']), align: pw.TextAlign.right),
      ],
    );
  }

  static pw.Widget _claimBox({
    required String claimNumber,
    required String authorizationNumber,
  }) {
    final hasInfo = claimNumber.isNotEmpty || authorizationNumber.isNotEmpty;

    return pw.Container(
      height: 76,
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: hasInfo
          ? pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  color: PdfColors.grey200,
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: pw.Text(
                    'Insurance / Extended Warranty',
                    style: const pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ),
                pw.Padding(
                  padding: const pw.EdgeInsets.fromLTRB(8, 7, 8, 4),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      if (claimNumber.isNotEmpty)
                        pw.Text(
                          'Claim Number:  $claimNumber',
                          style: const pw.TextStyle(fontSize: 8.8),
                        ),
                      if (authorizationNumber.isNotEmpty)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(top: 4),
                          child: pw.Text(
                            'Authorization Number:  $authorizationNumber',
                            style: const pw.TextStyle(fontSize: 8.8),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            )
          : pw.SizedBox(),
    );
  }

  static pw.Widget _totalsBox({
    required num subtotal,
    required String taxLabel,
    required Object? tax,
    required Object? total,
    required Map<String, num>? payments,
    required List<Map<String, dynamic>> paymentRows,
  }) {
    final paid = payments?['paid'] ?? 0;
    final pending = payments?['pending'] ?? 0;
    final remaining = payments?['remaining'] ?? 0;

    return pw.Container(
      // Invoices need room for any number of individual payment rows.
      height: payments == null ? 76 : null,
      padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 7),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: pw.Column(
        children: [
          _totalRow('Subtotal', _money(subtotal)),
          _totalRow(taxLabel, _money(tax)),
          pw.Divider(height: 10, color: PdfColors.grey600),
          _totalRow('Total', _money(total), bold: true),
          if (payments != null) ...[
            if (paymentRows.isNotEmpty)
              pw.Divider(height: 8, color: PdfColors.grey600),
            for (final payment in paymentRows)
              _totalRow(
                payment['label']?.toString() ?? 'Payment',
                _money(payment['amount']),
              ),
            pw.Divider(height: 8, color: PdfColors.grey600),
            _totalRow(
              'Total Payments Received',
              _money(paid + pending),
              bold: true,
            ),
            _totalRow('Balance Due', _money(remaining), bold: true),
          ],
        ],
      ),
    );
  }

  static pw.Widget _signatureBox({
    required Uint8List bytes,
    required String signerName,
    required DateTime? signedAt,
  }) {
    final signature = pw.MemoryImage(bytes);
    final dateText = signedAt == null
        ? ''
        : '${signedAt.month.toString().padLeft(2, '0')}/'
          '${signedAt.day.toString().padLeft(2, '0')}/'
          '${signedAt.year}';

    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            color: PdfColors.grey200,
            padding: const pw.EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 5,
            ),
            child: pw.Text(
              'Customer Signature',
              style: const pw.TextStyle(
                fontSize: 9.5,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(8, 8, 8, 7),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Expanded(
                  child: pw.SizedBox(
                    height: 48,
                    child: pw.Image(
                      signature,
                      fit: pw.BoxFit.contain,
                      alignment: pw.Alignment.centerLeft,
                    ),
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    if (signerName.isNotEmpty)
                      pw.Text(
                        signerName,
                        style: const pw.TextStyle(
                          fontSize: 8.8,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    if (dateText.isNotEmpty)
                      pw.Text(
                        'Signed: $dateText',
                        style: const pw.TextStyle(fontSize: 8.5),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _warrantyAllocationBox({
    required String company,
    required num approved,
    required num terminal,
    required num? processorFee,
    required num? retained,
    required bool actualReceipt,
    required num surchargeRate,
    required num customerBase,
    required String claim, required String authorization,
    required num customerResponsibility,
    required bool customerAllocationNeedsReview,
  }) {
    pw.Widget row(String label, num? value, {bool bold = false}) {
      return pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 3),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(
                label,
                style: pw.TextStyle(
                  fontSize: 8.8,
                  fontWeight:
                      bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                ),
              ),
            ),
            pw.Text(
              value == null ? 'Review required' : _money(value),
              style: pw.TextStyle(
                fontSize: bold ? 10 : 8.8,
                fontWeight:
                    bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              ),
            ),
          ],
        ),
      );
    }

    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            color: PdfColors.grey200,
            padding: const pw.EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 5,
            ),
            child: pw.Text(
              company.isEmpty
                  ? 'Extended Warranty Payment Allocation'
                  : 'Extended Warranty - $company',
              style: const pw.TextStyle(
                fontSize: 9.5,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(8, 7, 8, 7),
            child: pw.Column(
              children: [
                if (claim.isNotEmpty) pw.Text('Claim Number: $claim',style:const pw.TextStyle(fontSize:8.8)),
                if (authorization.isNotEmpty) pw.Text('Authorization Number: $authorization',style:const pw.TextStyle(fontSize:8.8)),
                row('Approved warranty amount', approved),
                row(surchargeRate>0 ? 'Warranty Card Payment Amount' : 'Warranty Check Payment Amount', terminal),
                if(surchargeRate>0) pw.Text('Credit card fee: ${(surchargeRate*100).toStringAsFixed(0)}% of warranty card amount',style:const pw.TextStyle(fontSize:8)),
                row('Customer portion before processing fee', customerAllocationNeedsReview ? null : customerBase),
                row('Credit Card Processing Fee\n(Customer Responsibility)', processorFee),
                pw.Divider(height: 8, color: PdfColors.grey500),
                row(
                  'Total Customer Responsibility',
                  customerAllocationNeedsReview ? null : customerResponsibility,
                  bold: true,
                ),
                pw.SizedBox(height: 3),
                pw.Text(
                  'Saved payment allocation. Payments are credited separately; see invoice balance for amount due.',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                ),
                if (customerAllocationNeedsReview) pw.Text(
                  'The saved allocation needs review before use.',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _fullWidthSection(
    String title,
    String body, {
    required double minHeight,
  }) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey600, width: 0.6),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            color: PdfColors.grey200,
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: pw.Text(
              title,
              style: const pw.TextStyle(
                fontSize: 9.5,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          pw.Container(
            constraints: pw.BoxConstraints(minHeight: minHeight),
            padding: const pw.EdgeInsets.fromLTRB(8, 7, 8, 8),
            child: body.isEmpty
                ? pw.SizedBox()
                : pw.Text(
                    body,
                    style: const pw.TextStyle(
                      fontSize: 8.5,
                      lineSpacing: 1.5,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _headerCell(
    String text, {
    pw.TextAlign align = pw.TextAlign.left,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      child: pw.Text(
        text,
        textAlign: align,
        style: const pw.TextStyle(
          fontWeight: pw.FontWeight.bold,
          fontSize: 8.2,
        ),
      ),
    );
  }

  static pw.Widget _bodyCell(
    String text, {
    pw.TextAlign align = pw.TextAlign.left,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      child: pw.Text(
        text,
        textAlign: align,
        style: const pw.TextStyle(fontSize: 8),
      ),
    );
  }

  static pw.Widget _totalRow(
    String label,
    String value, {
    bool bold = false,
  }) {
    final style = pw.TextStyle(
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      fontSize: bold ? 12 : 9.5,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: style),
          pw.Text(value, style: style),
        ],
      ),
    );
  }
}
