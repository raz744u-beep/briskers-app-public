import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

class NecTaxParty {
  const NecTaxParty({
    required this.name,
    required this.tin,
    required this.street,
    required this.city,
    required this.state,
    required this.postalCode,
    this.unit = '',
    this.country = 'US',
    this.phone = '',
  });

  final String name, tin, street, city, state, postalCode, unit, country, phone;

  String get maskedTin {
    final lastFour = tin.substring(tin.length - 4);
    return tin.length == 11 ? '***-**-$lastFour' : '**-***$lastFour';
  }

  static bool validTin(String text) =>
      RegExp(r'^(\d{3}-\d{2}-\d{4}|\d{2}-\d{7})$').hasMatch(text);

  bool get complete =>
      validTin(tin) &&
      [
        name,
        street,
        city,
        state,
        postalCode,
        country,
      ].every((field) => field.trim().isNotEmpty);
}

class NecRecipientForm {
  const NecRecipientForm({
    required this.party,
    required this.compensationCents,
    this.federalWithholdingCents,
    this.stateWithholdingCents,
    this.stateIncomeCents,
    this.payerStateNumber = '',
    this.accountNumber = '',
  });

  final NecTaxParty party;
  final int compensationCents;
  final int? federalWithholdingCents, stateWithholdingCents, stateIncomeCents;
  final String payerStateNumber, accountNumber;

  static int? parseAmount(String text) {
    final match = RegExp(
      r'^(\d{1,11}|\d{1,3}(?:,\d{3}){1,3})(?:\.(\d{1,2}))?$',
    ).firstMatch(text.trim());
    if (match == null) return null;
    final dollars = match[1]!.replaceAll(',', '');
    if (dollars.length > 11) return null;
    return int.parse(dollars) * 100 +
        int.parse((match[2] ?? '').padRight(2, '0'));
  }

  bool get complete =>
      party.complete &&
      compensationCents >= 0 &&
      [
        federalWithholdingCents,
        stateWithholdingCents,
        stateIncomeCents,
      ].every((amount) => amount == null || amount >= 0) &&
      ((stateWithholdingCents == null && stateIncomeCents == null) ||
          payerStateNumber.trim().isNotEmpty);
}

/// The backgrounds are pages 4–6 of the IRS Form 1099-NEC (Rev. 12-2026).
/// Source: https://www.irs.gov/pub/irs-pdf/f1099nec.pdf
/// Coordinates are PDF points from the top left of the original Letter pages.
class YearEnd1099Pdf {
  static const year = 2026;
  static final _amount = NumberFormat('#,##0.00', 'en_US');

  static Future<Uint8List> printPacket(
    NecTaxParty payer,
    List<NecRecipientForm> recipients,
  ) async {
    final pdf = pw.Document(title: '2026 Form 1099-NEC – Recipient copies');
    await addForms(pdf, payer, recipients, recipientCopies: true);
    return pdf.save();
  }

  static Future<pw.MemoryImage> _background(String name) async {
    final asset = await rootBundle.load('assets/irs_1099_nec_2026_$name.png');
    return pw.MemoryImage(
      asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
    );
  }

  static Future<void> addForms(
    pw.Document pdf,
    NecTaxParty payer,
    List<NecRecipientForm> recipients, {
    required bool recipientCopies,
  }) async {
    if (!payer.complete ||
        payer.phone.trim().isEmpty ||
        recipients.isEmpty ||
        recipients.any((form) => !form.complete)) {
      throw ArgumentError('Complete the payer and recipient tax details.');
    }
    final copyB = await _background('copy_b');
    final font = pw.Font.ttf(
      await rootBundle.load('assets/irs_1099_roboto_regular.ttf'),
    );
    final copy2 = recipientCopies ? await _background('copy_2') : null;
    final instructions = recipientCopies
        ? await _background('instructions')
        : null;

    for (final recipient in recipients) {
      _addForm(pdf, copyB, payer, recipient, font, maskTin: recipientCopies);
      if (instructions != null && copy2 != null) {
        pdf.addPage(_page([_art(instructions)]));
        _addForm(pdf, copy2, payer, recipient, font, maskTin: true);
      }
    }
  }

  static pw.Page _page(List<pw.Widget> layers, {pw.Font? font}) => pw.Page(
    pageFormat: PdfPageFormat.letter,
    margin: pw.EdgeInsets.zero,
    theme: font == null ? null : pw.ThemeData.withFont(base: font),
    build: (_) => pw.Stack(children: layers),
  );

  static pw.Widget _art(pw.MemoryImage image) => pw.Image(
    image,
    width: PdfPageFormat.letter.width,
    height: PdfPageFormat.letter.height,
    fit: pw.BoxFit.fill,
  );

  static pw.Widget _field(double x, double y, double w, String value) {
    if (value.isEmpty) return pw.SizedBox();
    return pw.Positioned(
      left: x,
      top: y,
      child: pw.SizedBox(
        width: w,
        height: 12,
        child: pw.FittedBox(
          fit: pw.BoxFit.scaleDown,
          alignment: pw.Alignment.centerLeft,
          child: pw.Text(value, style: const pw.TextStyle(fontSize: 10)),
        ),
      ),
    );
  }

  static String _money(int cents) => _amount.format(cents / 100);

  static void _addForm(
    pw.Document pdf,
    pw.MemoryImage background,
    NecTaxParty payer,
    NecRecipientForm form,
    pw.Font font, {
    required bool maskTin,
  }) {
    final recipient = form.party;
    pdf.addPage(
      _page([
        _art(background),
        _field(54, 53, 236, payer.name),
        _field(54, 83, 153, payer.street),
        _field(212, 83, 79, payer.unit),
        _field(54, 107, 153, payer.city),
        _field(212, 107, 79, payer.phone),
        _field(54, 131, 116, payer.state),
        _field(177, 131, 30, payer.country),
        _field(212, 131, 79, payer.postalCode),
        _field(54, 158, 116, payer.tin),
        _field(177, 158, 114, maskTin ? recipient.maskedTin : recipient.tin),
        _field(55, 195, 235, recipient.name),
        _field(54, 227, 188, recipient.street),
        _field(248, 227, 43, recipient.unit),
        _field(54, 251, 236, recipient.city),
        _field(54, 275, 116, recipient.state),
        _field(177, 275, 30, recipient.country),
        _field(212, 275, 79, recipient.postalCode),
        _field(54, 339, 236, form.accountNumber),
        _field(421, 94, 35, '$year'),
        _field(311, 131, 174, _money(form.compensationCents)),
        if (form.federalWithholdingCents case final amount?)
          _field(311, 311, 174, _money(amount)),
        if (form.stateWithholdingCents case final amount?)
          _field(311, 335, 82, _money(amount)),
        _field(400, 335, 95, form.payerStateNumber),
        if (form.stateIncomeCents case final amount?)
          _field(512, 335, 62, _money(amount)),
      ], font: font),
    );
  }
}
