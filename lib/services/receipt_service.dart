import 'dart:io';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';

class ReceiptService {
  static Future<File> generateReceipt({
    required String orderId,
    required Map<String, dynamic> profile,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    double? paidAmount,
    double? previousDebt,
    double? discount,
    bool isDebtPaymentOnly = false,
  }) async {
    final pdf = pw.Document();
    final currencyFormat =
        NumberFormat.currency(symbol: 'DA', decimalDigits: 2, locale: 'fr_DZ');
    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    final logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');

    // Calculate totals
    final double prevDebt = previousDebt ?? 0;
    final double currentTotal = totalAmount; // For normal orders
    final double appliedDiscount = discount ?? 0;

    // grandTotal should be (Previous Debt + Order Total) - Discount if we want it to be "Net Total Due"
    // Or maybe Grand Total = Prev Debt + Order Total, and then show discount.
    // The user said: Grand Total = Previous Debt + Order Total.
    // And then Amount Paid. Wait.
    // "Grand Total (Total général = Previous Debt + Order Total)"
    // "The Grand Total, Amount Paid, and Remaining Balance (Solde restant) must all be calculated after applying this discount."
    // This is slightly contradictory. If Grand Total = Prev + Order, then it's BEFORE discount.
    // If it's calculated AFTER discount, then Grand Total = Prev + Order - Discount.
    // I will go with Grand Total = (Prev + Order) - Discount to represent the net amount to be settled.

    final double grandTotal = prevDebt + currentTotal - appliedDiscount;
    final double paid = paidAmount ?? 0;
    final double remaining = grandTotal - paid;

    // Add page to PDF
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        build: (pw.Context context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // Header
              pw.Header(
                level: 0,
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.SvgImage(svg: logoSvg, width: 60, height: 60),
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        pw.Text('REÇU', // RECEIPT in French
                            style: pw.TextStyle(
                                fontSize: 24,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey)),
                        pw.Text('ID: #$orderId',
                            style: const pw.TextStyle(fontSize: 12)),
                        pw.Text('Date: ${dateFormat.format(DateTime.now())}',
                            style: const pw.TextStyle(fontSize: 12)),
                      ],
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 20),

              // Customer Info
              pw.Container(
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey400),
                  borderRadius:
                      const pw.BorderRadius.all(pw.Radius.circular(8)),
                ),
                padding: const pw.EdgeInsets.all(10),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Client:',
                            style:
                                pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 4),
                        pw.Text(profile['name'] ?? 'Client'),
                        pw.Text(profile['phone'] ?? ''),
                        pw.Text(profile['address'] ?? ''),
                      ],
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 30),

              // Items Table (Only if not Debt Payment Only)
              if (!isDebtPaymentOnly && items.isNotEmpty) ...[
                pw.Text('Détails de la Commande', // Order Details
                    style: pw.TextStyle(
                        fontSize: 14, fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 10),
                pw.Table.fromTextArray(
                  context: context,
                  border: null,
                  headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  headerDecoration:
                      const pw.BoxDecoration(color: PdfColors.grey200),
                  cellHeight: 30,
                  cellAlignments: {
                    0: pw.Alignment.centerLeft,
                    1: pw.Alignment.centerRight,
                    2: pw.Alignment.centerRight,
                    3: pw.Alignment.centerRight,
                  },
                  headers: ['Article', 'Qté', 'Prix Unit', 'Total'],
                  data: items.map((item) {
                    final quantity = item['quantity'] as int;
                    final total = (item['total_price'] as num).toDouble();
                    final unitPrice = total / quantity;
                    return [
                      item['product_name'],
                      '$quantity',
                      currencyFormat.format(unitPrice),
                      currencyFormat.format(total),
                    ];
                  }).toList(),
                ),
                pw.Divider(),
                pw.SizedBox(height: 20),
              ],

              if (isDebtPaymentOnly) ...[
                pw.Center(
                  child: pw.Text('PAIEMENT DE DETTE', // DEBT PAYMENT
                      style: pw.TextStyle(
                          fontSize: 18,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.blueGrey800)),
                ),
                pw.SizedBox(height: 20),
              ],

              // Totals Section
              pw.Container(
                alignment: pw.Alignment.centerRight,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    // Only show current order total if it's not a debt-only payment
                    if (!isDebtPaymentOnly)
                      _buildSummaryRow('Total Commande', currentTotal, true,
                          currencyFormat), // Order Total

                    pw.SizedBox(height: 5),

                    // Conditional Previous Debt
                    if (prevDebt > 0)
                      _buildSummaryRow('Dette Précédente', prevDebt, false,
                          currencyFormat, // Previous Debt
                          color: PdfColors.red700),

                    // Conditional Discount
                    if (appliedDiscount > 0)
                      _buildSummaryRow('Remise appliquée', appliedDiscount,
                          false, currencyFormat,
                          color: PdfColors.orange800),

                    // Only show Totals/Grand Total/Paid/Remaining if there's debt or discount
                    // If it's a simple cash order with no history, Total Commande is enough.
                    if (prevDebt > 0 ||
                        appliedDiscount > 0 ||
                        remaining > 0) ...[
                      pw.Divider(),
                      _buildSummaryRow('Total Général', grandTotal, true,
                          currencyFormat, // Grand Total
                          fontSize: 16),
                      pw.SizedBox(height: 10),
                      if (paidAmount != null)
                        _buildSummaryRow('Montant Payé', paid, true,
                            currencyFormat, // Amount Paid
                            color: PdfColors.green700),
                      pw.SizedBox(height: 10),
                      pw.Divider(thickness: 2),
                      _buildSummaryRow(
                          'Reste à Payer (Dette)',
                          remaining,
                          true, // Remaining Balance
                          currencyFormat,
                          color: remaining > 0
                              ? PdfColors.red700
                              : PdfColors.black,
                          fontSize: 18),
                    ],
                  ],
                ),
              ),

              pw.Spacer(),

              // Footer
              pw.Center(
                child: pw.Text(
                    'Merci pour votre confiance !', // Thank you for your business
                    style: const pw.TextStyle(color: PdfColors.grey)),
              ),
            ],
          );
        },
      ),
    );

    // Save File
    final output = await getTemporaryDirectory();
    final file = File('${output.path}/recu_$orderId.pdf');
    await file.writeAsBytes(await pdf.save());
    return file;
  }

  static Future<File> generateBatchReceipt({
    required List<Map<String, dynamic>> orders,
    required Map<String, dynamic> profile,
  }) async {
    final pdf = pw.Document();
    final currencyFormat =
        NumberFormat.currency(symbol: 'DA', decimalDigits: 2, locale: 'fr_DZ');
    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    final logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');

    for (var order in orders) {
      final items = List<Map<String, dynamic>>.from(order['items'] as List);
      final totalAmount = (order['total_amount'] as num).toDouble();
      final paidAmount = order['paid_amount'] != null
          ? (order['paid_amount'] as num).toDouble()
          : null;
      final orderId = order['id'].toString().substring(0, 8).toUpperCase();

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          build: (pw.Context context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Header
                pw.Header(
                  level: 0,
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.SvgImage(svg: logoSvg, width: 60, height: 60),
                      pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.end,
                        children: [
                          pw.Text('ARCHIVE REÇU',
                              style: pw.TextStyle(
                                  fontSize: 24,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.grey)),
                          pw.Text('ID: #$orderId',
                              style: const pw.TextStyle(fontSize: 12)),
                          pw.Text(
                              'Date: ${order['created_at'].toString().split('T')[0]}',
                              style: const pw.TextStyle(fontSize: 12)),
                        ],
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 20),
                // Customer Info
                pw.Text('Client: ${profile['name'] ?? 'Client'}',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                pw.SizedBox(height: 10),
                pw.Table.fromTextArray(
                  context: context,
                  headers: ['Article', 'Qté', 'Total'],
                  data: items.map((item) {
                    return [
                      item['product_name'],
                      '${item['quantity']}',
                      currencyFormat
                          .format((item['total_price'] as num).toDouble()),
                    ];
                  }).toList(),
                ),
                pw.Divider(),
                pw.Container(
                  alignment: pw.Alignment.centerRight,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      _buildSummaryRow(
                          'Total', totalAmount, true, currencyFormat),
                      if (paidAmount != null)
                        _buildSummaryRow(
                            'Payé', paidAmount, true, currencyFormat,
                            color: PdfColors.green),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    final output = await getTemporaryDirectory();
    final file = File('${output.path}/archive_commandes.pdf');
    await file.writeAsBytes(await pdf.save());
    return file;
  }

  static pw.Widget _buildSummaryRow(
      String label, double amount, bool isBold, NumberFormat format,
      {PdfColor? color, double fontSize = 14}) {
    return pw.Row(
      mainAxisSize: pw.MainAxisSize.min,
      mainAxisAlignment: pw.MainAxisAlignment.end,
      children: [
        pw.Text('$label: ',
            style: pw.TextStyle(
                fontSize: fontSize,
                fontWeight:
                    isBold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        pw.Text(format.format(amount),
            style: pw.TextStyle(
                fontSize: fontSize,
                fontWeight: pw.FontWeight.bold,
                color: color ?? PdfColors.black)),
      ],
    );
  }
}
