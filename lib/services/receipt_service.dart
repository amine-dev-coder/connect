import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:path_provider/path_provider.dart';
import 'package:intl/intl.dart';
import '../l10n/app_localizations.dart';

class ReceiptService {
  static Future<File> generateReceipt({
    required String orderId,
    required Map<String, dynamic> profile,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    double? paidAmount,
    double? previousDebt,
    double? discount,
    String? paymentMethod,
    bool isDebtPaymentOnly = false,
    bool isSupplierReceipt = false,
    bool isCopy = false,
    bool isReturnReceipt = false,
    String? parentTransactionId,
    double? exactDebtAfter,
    bool isPreOrder = false,
    String? preOrderType,
    DateTime? validUntil,
    String? allocationLabel,
  }) async {
    String logoSvg = '';
    try {
      logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');
    } catch (e) {
      debugPrint('RECEIPT ERROR: Could not load logo SVG: $e');
    }

    final params = {
      'orderId': orderId,
      'profile': profile,
      'items': items,
      'totalAmount': totalAmount,
      'paidAmount': paidAmount,
      'previousDebt': previousDebt,
      'discount': discount,
      'paymentMethod': paymentMethod,
      'isDebtPaymentOnly': isDebtPaymentOnly,
      'isSupplierReceipt': isSupplierReceipt,
      'isCopy': isCopy,
      'isReturnReceipt': isReturnReceipt,
      'parentTransactionId': parentTransactionId,
      'exactDebtAfter': exactDebtAfter,
      'isPreOrder': isPreOrder,
      'preOrderType': preOrderType,
      'validUntilIso': validUntil?.toUtc().toIso8601String(),
      'allocationLabel': allocationLabel,
      'logoSvg': logoSvg,
    };

    final bytes = await compute(_generatePdfBytes, params);

    try {
      debugPrint('RECEIPT: Saving PDF to storage...');
      final output = await getTemporaryDirectory();
      final file = File('${output.path}/recu_$orderId.pdf');
      await file.writeAsBytes(bytes);
      debugPrint('RECEIPT SUCCESS: Created PDF at ${file.path} (${bytes.length} bytes)');
      return file;
    } catch (e) {
      debugPrint('RECEIPT ERROR: Could not save PDF file: $e');
      rethrow;
    }
  }

  static Future<Uint8List> _generatePdfBytes(Map<String, dynamic> params) async {
    final String orderId = params['orderId'];
    final Map<String, dynamic> profile = params['profile'];
    final List<Map<String, dynamic>> items = List<Map<String, dynamic>>.from(params['items']);
    final double totalAmount = params['totalAmount'];
    final double? paidAmount = params['paidAmount'];
    final double? previousDebt = params['previousDebt'];
    final double? discount = params['discount'];
    final String? paymentMethod = params['paymentMethod'];
    final bool isDebtPaymentOnly = params['isDebtPaymentOnly'];
    final bool isSupplierReceipt = params['isSupplierReceipt'];
    final bool isCopy = params['isCopy'];
    final bool isReturnReceipt = params['isReturnReceipt'];
    final String? parentTransactionId = params['parentTransactionId'];
    final double? exactDebtAfter = params['exactDebtAfter'];
    final bool isPreOrder = params['isPreOrder'];
    final String? preOrderType = params['preOrderType'];
    final String? validUntilIso = params['validUntilIso'] as String?;
    final DateTime? validUntil = validUntilIso != null ? DateTime.tryParse(validUntilIso) : null;
    final String? allocationLabel = params['allocationLabel'] as String?;
    final String logoSvg = params['logoSvg'];

    String formattedRef;
    if (orderId.startsWith('#')) {
      formattedRef = orderId;
    } else if (isReturnReceipt) {
      final clean = orderId.replaceAll('-', '');
      final hex = (clean.length > 8 ? clean.substring(0, 8) : clean).toUpperCase();
      formattedRef = '${isSupplierReceipt ? '#AVF-' : '#AVR-'}$hex';
    } else if (isPreOrder) {
      final clean = orderId.replaceAll('-', '');
      final hex = (clean.length > 8 ? clean.substring(0, 8) : clean).toUpperCase();
      final prefix = switch (preOrderType) {
        'devis' => '#PRO-',
        'bon_commande' => '#BC-',
        'avoir_client' => '#AVR-',
        'avoir_fournisseur' => '#AVF-',
        _ => '#',
      };
      formattedRef = '$prefix$hex';
    } else {
      formattedRef = '#${orderId.length > 8 ? orderId.substring(0, 8).toUpperCase() : orderId}';
    }

    // FORCE FRENCH LOCALE FOR RECEIPTS
    final l10n = await AppLocalizations.delegate.load(const Locale('fr'));

    final pdf = pw.Document();
    final currencyFormat = NumberFormat.currency(
      symbol: 'DA',
      decimalDigits: 2,
      locale: 'fr_DZ',
    );
    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    // Calculate totals
    final double prevDebt = previousDebt ?? 0;
    final double currentTotal = totalAmount;
    final double appliedDiscount = discount ?? 0;

    final double grandTotal = prevDebt + currentTotal - appliedDiscount;
    final double paid = paidAmount ?? 0;
    final double remaining = exactDebtAfter ?? (grandTotal - paid);

    // Determine Title based on transaction type (Strictly French)
    final bool isPaymentOnly =
        !isPreOrder && (isDebtPaymentOnly || (items.isEmpty && (paidAmount ?? 0) > 0 && !isReturnReceipt));
    
    String mainTitle = isPreOrder
        ? (preOrderType == 'devis' ? 'FACTURE PROFORMA' : 'BON DE COMMANDE')
        : isPaymentOnly
        ? l10n.paymentReceipt
        : (isReturnReceipt
            ? (isSupplierReceipt ? 'Bon de Retour Fournisseur' : 'Bon de Retour Client')
            : (isSupplierReceipt ? l10n.purchaseInvoice : l10n.salesInvoice));

    debugPrint('RECEIPT: Building document components for $mainTitle...');

    pdf.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(
          1200,
          double.infinity,
          marginAll: 0,
        ).copyWith(marginTop: 20, marginBottom: 20),
        build: (pw.Context context) {
          return pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 20),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Header
                pw.Header(
                  level: 0,
                  margin: pw.EdgeInsets.zero,
                  padding: pw.EdgeInsets.zero,
                  decoration: const pw.BoxDecoration(border: null),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      if (logoSvg.isNotEmpty)
                        pw.SvgImage(svg: logoSvg, width: 100, height: 100)
                      else
                        pw.SizedBox(width: 100, height: 100),
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.end,
                          children: [
                            pw.Text(
                              _sanitize(mainTitle),
                              style: pw.TextStyle(
                                fontSize: 45,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.black,
                              ),
                              textAlign: pw.TextAlign.right,
                            ),
                            pw.SizedBox(height: 5),
                            pw.Text(
                              _sanitize('Connect Store'),
                              style: pw.TextStyle(
                                fontSize: 35,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey700,
                              ),
                            ),
                            pw.Text(
                              'Réf: $formattedRef',
                              style: pw.TextStyle(fontSize: 28, fontWeight: pw.FontWeight.bold),
                            ),
                            if (parentTransactionId != null)
                              pw.Text(
                                'Réf Origine: ${isSupplierReceipt ? '#ACH-' : '#FAC-'}${parentTransactionId.replaceAll('-', '').substring(0, parentTransactionId.replaceAll('-', '').length > 8 ? 8 : parentTransactionId.replaceAll('-', '').length).toUpperCase()}',
                                style: const pw.TextStyle(fontSize: 22, color: PdfColors.grey700),
                              ),
                            pw.Text(
                              'Date: ${dateFormat.format(DateTime.now())}',
                              style: pw.TextStyle(
                                fontSize: 35,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                            if (isPreOrder && validUntil != null)
                              pw.Text(
                                'Valable jusqu\'au: ${DateFormat('dd/MM/yyyy').format(validUntil.toUtc().add(const Duration(hours: 1)))}',
                                style: const pw.TextStyle(fontSize: 28, color: PdfColors.grey800),
                              ),
                            if (isCopy)
                              pw.Text(
                                '*** DUPLICATA - COPIE ***',
                                style: pw.TextStyle(
                                  fontSize: 40,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.red900,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 40),

                // Customer/Supplier Info
                pw.Container(
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey400, width: 2),
                    borderRadius: const pw.BorderRadius.all(
                      pw.Radius.circular(15),
                    ),
                  ),
                  padding: const pw.EdgeInsets.all(20),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              _sanitize(
                                isSupplierReceipt
                                    ? l10n.supplierLabel
                                    : l10n.clientLabel,
                              ),
                              style: pw.TextStyle(
                                fontWeight: pw.FontWeight.bold,
                                fontSize: 25,
                                color: PdfColors.grey700,
                              ),
                            ),
                            pw.SizedBox(height: 10),
                            pw.Text(
                              _sanitize(
                                profile['name'] ??
                                    (isSupplierReceipt
                                        ? l10n.supplier
                                        : l10n.client),
                              ),
                              style: pw.TextStyle(
                                fontWeight: pw.FontWeight.bold,
                                fontSize: 40,
                              ),
                            ),
                            if (profile['phone'] != null &&
                                profile['phone'].toString().isNotEmpty &&
                                profile['phone'].toString().toLowerCase() !=
                                    'null')
                              pw.Text(
                                '${l10n.telLabel} ${_sanitize(profile['phone'])}',
                                style: const pw.TextStyle(fontSize: 25),
                              ),
                            if (profile['address'] != null &&
                                profile['address'].toString().isNotEmpty &&
                                profile['address'].toString().toLowerCase() !=
                                    'null')
                              pw.Text(
                                '${l10n.addressLabel} ${_sanitize(profile['address'])}',
                                style: const pw.TextStyle(fontSize: 25),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 50),

                // Items Table (Only if not Debt Payment Only)
                if (!isDebtPaymentOnly && items.isNotEmpty) ...[
                  pw.Text(
                    _sanitize(
                      isSupplierReceipt ? l10n.items : l10n.orderDetails,
                    ),
                    style: pw.TextStyle(
                      fontSize: 35,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 15),
                  pw.Divider(thickness: 3, color: PdfColors.black),
                  pw.SizedBox(height: 10),
                  // Custom Stacked Items for Thermal Printers
                  ...items.map((item) {
                    final quantityNum = item['quantity'] as num;
                    final displayQuantity = quantityNum == quantityNum.toInt() ? quantityNum.toInt().toString() : quantityNum.toString();
                    final total = (item['total_price'] as num).toDouble();
                    final discountPercent = (item['discount_percent'] as num?)?.toDouble() ?? 0.0;
                    final unitPrice = (item['unit_price'] as num?)?.toDouble() ?? (total / quantityNum);

                    return pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 10),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          // Article Name & Brand
                          pw.Text(
                            _sanitize(
                                "${item['product_name']}${item['brand'] != null && item['brand'].toString().isNotEmpty ? ' ${item['brand']}' : ''}"),
                            style: pw.TextStyle(
                              fontSize: 35,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                          if (item['reference'] != null &&
                              item['reference'].toString().isNotEmpty)
                            pw.Text(
                              _sanitize(item['reference'].toString()),
                              style: pw.TextStyle(
                                fontSize: 28,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey800,
                                fontStyle: pw.FontStyle.italic,
                              ),
                            ),
                          pw.SizedBox(height: 5),
                          // Qty x Price     Total
                          pw.Row(
                            mainAxisAlignment:
                                pw.MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: pw.CrossAxisAlignment.center,
                            children: [
                              pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(
                                    '$displayQuantity x ${currencyFormat.format(unitPrice)}',
                                    style: pw.TextStyle(
                                      fontSize: 45,
                                      fontWeight: pw.FontWeight.bold,
                                    ),
                                  ),
                                  if (discountPercent > 0)
                                    pw.Text(
                                      'Remise: ${discountPercent.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}%',
                                      style: const pw.TextStyle(
                                        fontSize: 28,
                                        color: PdfColors.grey700,
                                      ),
                                    ),
                                ],
                              ),
                              pw.Text(
                                currencyFormat.format(total),
                                style: pw.TextStyle(
                                  fontSize: 45,
                                  fontWeight: pw.FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          pw.SizedBox(height: 10),
                          pw.Divider(
                            color: PdfColors.grey400,
                            borderStyle: pw.BorderStyle.dashed,
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                  pw.SizedBox(height: 25),
                ],

                if (isDebtPaymentOnly) ...[
                  pw.Center(
                    child: pw.Text(
                      _sanitize(l10n.paymentReceipt),
                      style: pw.TextStyle(
                        fontSize: 45,
                        fontWeight: pw.FontWeight.bold,
                        color: isSupplierReceipt
                            ? PdfColors.red900
                            : PdfColors.blueGrey800,
                      ),
                    ),
                  ),
                  pw.SizedBox(height: 50),
                ],

                // Totals Section
                pw.Container(
                  alignment: pw.Alignment.centerRight,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      if (isReturnReceipt) ...[
                        // For return receipts, we just show the return total and the final balance
                        _buildSummaryRow(
                          'Total Retour',
                          currentTotal,
                          true,
                          currencyFormat,
                        ),
                        pw.SizedBox(height: 15),
                        pw.Divider(thickness: 2),
                        _buildSummaryRow(
                          'Solde Actuel',
                          exactDebtAfter ?? prevDebt, // Use exact historical debt if provided, otherwise fallback
                          true,
                          currencyFormat,
                          fontSize: 45,
                        ),
                      ] else if (isPreOrder) ...[
                        // Pre-order just shows totals, discounts, no debts
                        _buildSummaryRow(
                          'Sous-total',
                          currentTotal,
                          true,
                          currencyFormat,
                        ),
                        if (appliedDiscount > 0)
                          _buildSummaryRow(
                            l10n.appliedDiscount,
                            appliedDiscount,
                            true,
                            currencyFormat,
                            color: PdfColors.black,
                          ),
                        pw.Divider(thickness: 2),
                        _buildSummaryRow(
                          'Total Net',
                          currentTotal - appliedDiscount,
                          true,
                          currencyFormat,
                          fontSize: 45,
                        ),
                      ] else ...[
                        // Standard math logic for sales and purchases
                        if (!isPaymentOnly || currentTotal > 0)
                          _buildSummaryRow(
                            isSupplierReceipt ? l10n.totalPurchase : l10n.total,
                            currentTotal,
                            true,
                            currencyFormat,
                          ),

                        pw.SizedBox(height: 10),

                        // Previous Debt (Show always if non-zero, even in payment receipts)
                        if (prevDebt != 0)
                          _buildSummaryRow(
                            l10n.previousDebt,
                            prevDebt,
                            true,
                            currencyFormat,
                            color: PdfColors.black,
                          ),

                        // Discount
                        if (appliedDiscount > 0)
                          _buildSummaryRow(
                            l10n.appliedDiscount,
                            appliedDiscount,
                            true,
                            currencyFormat,
                            color: PdfColors.black,
                          ),

                        if (prevDebt != 0 ||
                            appliedDiscount > 0 ||
                            remaining != 0 ||
                            isSupplierReceipt) ...[
                          pw.Divider(thickness: 2),
                          _buildSummaryRow(
                            l10n.totalBalance,
                            grandTotal,
                            true,
                            currencyFormat,
                            fontSize: 45,
                          ),
                          pw.SizedBox(height: 25),
                          if (paidAmount != null)
                            _buildSummaryRow(
                              l10n.paymentMade,
                              paid,
                              true,
                              currencyFormat,
                              color: PdfColors.black,
                            ),
                          if (paymentMethod != null && paymentMethod.isNotEmpty)
                            _buildSummaryRow(
                              'Mode de Paiement',
                              0,
                              true,
                              currencyFormat,
                              customValue: paymentMethod,
                            ),
                          if (isDebtPaymentOnly &&
                              allocationLabel != null &&
                              allocationLabel.isNotEmpty)
                            _buildSummaryRow(
                              'Imputation',
                              0,
                              true,
                              currencyFormat,
                              customValue: _sanitize(allocationLabel),
                            ),
                          pw.SizedBox(height: 25),
                          pw.Divider(thickness: 5),
                          _buildSummaryRow(
                            l10n.newBalance,
                            remaining,
                            true,
                            currencyFormat,
                            color: PdfColors.black,
                            fontSize: 50,
                          ),
                        ],
                      ],
                    ],
                  ),
                ),

                pw.SizedBox(height: 80),

                // Footer
                pw.Center(
                  child: pw.Column(
                    children: [
                      pw.Text(
                        _sanitize(l10n.footerText),
                        style: const pw.TextStyle(
                          color: PdfColors.grey,
                          fontSize: 25,
                        ),
                      ),
                      pw.SizedBox(height: 10),
                      pw.Text(
                        _sanitize(l10n.thankYou),
                        style: pw.TextStyle(
                          color: PdfColors.black,
                          fontWeight: pw.FontWeight.bold,
                          fontSize: 35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );

    return await pdf.save();
  }

  static Future<File> generateBatchReceipt({
    required List<Map<String, dynamic>> orders,
    required Map<String, dynamic> profile,
  }) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('fr'));
    final pdf = pw.Document();
    final currencyFormat = NumberFormat.currency(
      symbol: 'DA',
      decimalDigits: 2,
      locale: 'fr_DZ',
    );

    String logoSvg = '';
    try {
      logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');
    } catch (e) {
      debugPrint('RECEIPT ERROR (Batch): Could not load logo SVG: $e');
    }

    for (var order in orders) {
      final items = List<Map<String, dynamic>>.from(order['items'] as List);
      final totalAmount = (order['total_amount'] as num).toDouble();
      final paidAmount = order['paid_amount'] != null
          ? (order['paid_amount'] as num).toDouble()
          : null;
      final orderId = order['id'].toString().substring(0, 8).toUpperCase();

      pdf.addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(
            1200,
            double.infinity,
            marginAll: 0,
          ).copyWith(marginTop: 20, marginBottom: 20),
          build: (pw.Context context) {
            return pw.Padding(
              padding: const pw.EdgeInsets.symmetric(horizontal: 20),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Header(
                    level: 0,
                    margin: pw.EdgeInsets.zero,
                    padding: pw.EdgeInsets.zero,
                    decoration: const pw.BoxDecoration(border: null),
                    child: pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        if (logoSvg.isNotEmpty)
                          pw.SvgImage(svg: logoSvg, width: 80, height: 80)
                        else
                          pw.SizedBox(width: 80, height: 80),
                        pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.end,
                          children: [
                            pw.Text(
                              _sanitize(l10n.archiveReceipt),
                              style: pw.TextStyle(
                                fontSize: 40,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.grey,
                              ),
                            ),
                            pw.Text(
                              'ID: #$orderId',
                              style: const pw.TextStyle(fontSize: 25),
                            ),
                            pw.Text(
                              "Date: ${DateTime.parse(order['created_at'].toString()).toLocal().toString().split(' ')[0]}",
                              style: pw.TextStyle(
                                fontSize: 35,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  pw.SizedBox(height: 50),
                  pw.Text(
                    '${l10n.clientLabel} ${_sanitize(profile['name'] ?? l10n.client)}',
                    style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      fontSize: 35,
                    ),
                  ),
                  pw.SizedBox(height: 25),
                  pw.TableHelper.fromTextArray(
                    context: context,
                    headerStyle: pw.TextStyle(
                      fontSize: 30,
                      fontWeight: pw.FontWeight.bold,
                    ),
                    cellStyle: pw.TextStyle(
                      fontSize: 40,
                      fontWeight: pw.FontWeight.bold,
                    ),
                    headers: [l10n.items, l10n.qty, l10n.total],
                    data: items.map((item) {
                      return [
                        pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            // Article Name & Brand
                            pw.Text(
                              _sanitize(
                                  "${item['product_name']}${item['brand'] != null && item['brand'].toString().isNotEmpty ? ' ${item['brand']}' : ''}"),
                              style: pw.TextStyle(
                                fontSize: 40,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                            if (item['reference'] != null &&
                                item['reference'].toString().isNotEmpty)
                              pw.Text(
                                _sanitize(item['reference'].toString()),
                                style: pw.TextStyle(
                                  fontSize: 32,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.grey800,
                                  fontStyle: pw.FontStyle.italic,
                                ),
                              ),
                          ],
                        ),
                        '${item['quantity']}',
                        currencyFormat.format(
                          (item['total_price'] as num).toDouble(),
                        ),
                      ];
                    }).toList(),
                  ),
                  pw.Divider(thickness: 3),
                  pw.Container(
                    alignment: pw.Alignment.centerRight,
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        _buildSummaryRow(
                          l10n.total,
                          totalAmount,
                          true,
                          currencyFormat,
                        ),
                        if (paidAmount != null)
                          _buildSummaryRow(
                            l10n.paidAmount,
                            paidAmount,
                            true,
                            currencyFormat,
                            color: PdfColors.black,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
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
    String label,
    double amount,
    bool isBold,
    NumberFormat format, {
    PdfColor? color,
    double fontSize = 35,
    String? customValue,
  }) {
    return pw.Row(
      mainAxisSize: pw.MainAxisSize.min,
      mainAxisAlignment: pw.MainAxisAlignment.end,
      children: [
        pw.Text(
          '${_sanitize(label)}: ',
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
        pw.Text(
          customValue ?? format.format(amount),
          style: pw.TextStyle(
            fontSize: fontSize,
            fontWeight: pw.FontWeight.bold,
            color: color ?? PdfColors.black,
          ),
        ),
      ],
    );
  }

  static String _sanitize(dynamic input) {
    if (input == null) return '';
    String str = input.toString();
    str = str
        .replaceAll('é', 'e')
        .replaceAll('è', 'e')
        .replaceAll('ê', 'e')
        .replaceAll('à', 'a')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('ï', 'i')
        .replaceAll('ô', 'o')
        .replaceAll('û', 'u')
        .replaceAll('ù', 'u')
        .replaceAll('ç', 'c')
        .replaceAll('É', 'E')
        .replaceAll('È', 'E')
        .replaceAll('Ê', 'E')
        .replaceAll('À', 'A')
        .replaceAll('Â', 'A')
        .replaceAll('Î', 'I')
        .replaceAll('Ï', 'I')
        .replaceAll('Ô', 'O')
        .replaceAll('Û', 'U')
        .replaceAll('Ù', 'U')
        .replaceAll('Ç', 'C');

    final List<int> codeUnits = [];
    for (int i = 0; i < str.length; i++) {
      int codeUnit = str.codeUnitAt(i);
      if (codeUnit >= 32 && codeUnit <= 126) {
        codeUnits.add(codeUnit);
      } else {
        codeUnits.add(32);
      }
    }
    return String.fromCharCodes(codeUnits).trim();
  }
}
