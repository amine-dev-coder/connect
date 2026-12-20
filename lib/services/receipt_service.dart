import 'dart:convert';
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
  static Map<String, Uint8List>? _cachedFontBytes;

  static Future<Map<String, Uint8List>> _loadFontBytes() async {
    if (_cachedFontBytes != null) return _cachedFontBytes!;
    try {
      final results = await Future.wait([
        rootBundle.load('assets/fonts/arial.ttf'),
        rootBundle.load('assets/fonts/arialbd.ttf'),
        rootBundle.load('assets/fonts/ariali.ttf'),
      ]);
      _cachedFontBytes = {
        'regular': results[0].buffer.asUint8List(),
        'bold': results[1].buffer.asUint8List(),
        'italic': results[2].buffer.asUint8List(),
      };
      return _cachedFontBytes!;
    } catch (e) {
      debugPrint('RECEIPT WARNING: Could not load bundled Arial TTF fonts: $e');
      return const {};
    }
  }

  static pw.ThemeData? _buildTheme(Map<String, Uint8List>? fonts) {
    if (fonts == null ||
        fonts['regular'] == null ||
        fonts['bold'] == null ||
        fonts['italic'] == null) {
      return null;
    }
    return pw.ThemeData.withFont(
      base: pw.Font.ttf(ByteData.sublistView(fonts['regular']!)),
      bold: pw.Font.ttf(ByteData.sublistView(fonts['bold']!)),
      italic: pw.Font.ttf(ByteData.sublistView(fonts['italic']!)),
    );
  }

  static pw.TextDirection _textDir(String text) {
    return RegExp(r'[\u0600-\u06FF]').hasMatch(text)
        ? pw.TextDirection.rtl
        : pw.TextDirection.ltr;
  }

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
    bool isPendingOrder = false,
    String? preOrderType,
    DateTime? validUntil,
    String? allocationLabel,
    DateTime? createdAt,
  }) async {
    String logoSvg = '';
    try {
      logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');
    } catch (e) {
      debugPrint('RECEIPT ERROR: Could not load logo SVG: $e');
    }
    final fontBytes = await _loadFontBytes();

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
      'isPendingOrder': isPendingOrder,
      'preOrderType': preOrderType,
      'validUntilIso': validUntil?.toUtc().toIso8601String(),
      'createdAtIso': createdAt?.toUtc().toIso8601String(),
      'allocationLabel': allocationLabel,
      'logoSvg': logoSvg,
      'fonts': fontBytes,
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
    final bool isPendingOrder = params['isPendingOrder'] == true;
    final String? preOrderType = params['preOrderType'];
    final String? validUntilIso = params['validUntilIso'] as String?;
    final DateTime? validUntil = validUntilIso != null ? DateTime.tryParse(validUntilIso) : null;
    final String? createdAtIso = params['createdAtIso'] as String?;
    final DateTime effectiveAlgiersTime =
        ((createdAtIso != null ? DateTime.tryParse(createdAtIso) : null) ??
                DateTime.now())
            .toUtc()
            .add(const Duration(hours: 1));
    final String? allocationLabel = params['allocationLabel'] as String?;
    final String logoSvg = params['logoSvg'];
    final rawFonts = params['fonts'];
    final Map<String, Uint8List>? fontBytes = rawFonts is Map
        ? rawFonts.map(
            (k, v) => MapEntry(k.toString(), v as Uint8List),
          )
        : null;
    final pdfTheme = _buildTheme(fontBytes);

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

    final pdf = pw.Document(theme: pdfTheme);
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
        : isPendingOrder
        ? 'BON DE COMMANDE'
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
                              'Date: ${dateFormat.format(effectiveAlgiersTime)}',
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
                            pw.Builder(
                              builder: (_) {
                                final nameText = _sanitize(
                                  profile['name'] ??
                                      (isSupplierReceipt
                                          ? l10n.supplier
                                          : l10n.client),
                                );
                                return pw.Text(
                                  nameText,
                                  textDirection: _textDir(nameText),
                                  style: pw.TextStyle(
                                    fontWeight: pw.FontWeight.bold,
                                    fontSize: 40,
                                  ),
                                );
                              },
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
                              pw.Builder(
                                builder: (_) {
                                  final addrText = _sanitize(profile['address']);
                                  return pw.Text(
                                    '${l10n.addressLabel} $addrText',
                                    textDirection: _textDir(addrText),
                                    style: const pw.TextStyle(fontSize: 25),
                                  );
                                },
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
                          pw.Builder(
                            builder: (_) {
                              final itemLabel = _sanitize(
                                "${item['product_name']}${item['brand'] != null && item['brand'].toString().isNotEmpty ? ' ${item['brand']}' : ''}",
                              );
                              return pw.Text(
                                itemLabel,
                                textDirection: _textDir(itemLabel),
                                style: pw.TextStyle(
                                  fontSize: 35,
                                  fontWeight: pw.FontWeight.bold,
                                ),
                              );
                            },
                          ),
                          if (item['reference'] != null &&
                              item['reference'].toString().isNotEmpty)
                            pw.Builder(
                              builder: (_) {
                                final refText = _sanitize(
                                  item['reference'].toString(),
                                );
                                return pw.Text(
                                  refText,
                                  textDirection: _textDir(refText),
                                  style: pw.TextStyle(
                                    fontSize: 28,
                                    fontWeight: pw.FontWeight.bold,
                                    color: PdfColors.grey800,
                                    fontStyle: pw.FontStyle.italic,
                                  ),
                                );
                              },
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
    final fontBytes = await _loadFontBytes();
    final pdf = pw.Document(theme: _buildTheme(fontBytes));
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
      dynamic rawItems = order['items'];
      if (rawItems is String) {
        try {
          rawItems = jsonDecode(rawItems);
        } catch (_) {
          rawItems = const [];
        }
      }
      final items = (rawItems is List)
          ? rawItems
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];
      final totalAmount = (order['total_amount'] as num?)?.toDouble() ?? 0.0;
      final paidAmount = order['paid_amount'] != null
          ? (order['paid_amount'] as num).toDouble()
          : null;
      final rawId = order['id']?.toString() ?? '';
      final orderId = (rawId.length > 8 ? rawId.substring(0, 8) : rawId)
          .toUpperCase();
      final rawCreated = DateTime.tryParse(order['created_at']?.toString() ?? '');
      final algiersCreated = (rawCreated ?? DateTime.now())
          .toUtc()
          .add(const Duration(hours: 1));
      final dateStr =
          '${algiersCreated.day.toString().padLeft(2, '0')}/${algiersCreated.month.toString().padLeft(2, '0')}/${algiersCreated.year} ${algiersCreated.hour.toString().padLeft(2, '0')}:${algiersCreated.minute.toString().padLeft(2, '0')}';

      pdf.addPage(
        pw.Page(
          pageFormat: const PdfPageFormat(
            1200,
            double.infinity,
            marginAll: 0,
          ).copyWith(marginTop: 20, marginBottom: 20),
          build: (pw.Context context) {
            final clientName = _sanitize(profile['name'] ?? l10n.client);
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
                              'Date: $dateStr',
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
                  pw.Row(
                    children: [
                      pw.Text(
                        '${_sanitize(l10n.clientLabel)} ',
                        style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold,
                          fontSize: 35,
                        ),
                      ),
                      pw.Text(
                        clientName,
                        textDirection: _textDir(clientName),
                        style: pw.TextStyle(
                          fontWeight: pw.FontWeight.bold,
                          fontSize: 35,
                        ),
                      ),
                    ],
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
                      final nameStr = _sanitize(
                        "${item['product_name']}${item['brand'] != null && item['brand'].toString().isNotEmpty ? ' ${item['brand']}' : ''}",
                      );
                      final refStr = item['reference'] != null &&
                              item['reference'].toString().isNotEmpty
                          ? _sanitize(item['reference'].toString())
                          : '';
                      return [
                        pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            // Article Name & Brand
                            pw.Text(
                              nameStr,
                              textDirection: _textDir(nameStr),
                              style: pw.TextStyle(
                                fontSize: 40,
                                fontWeight: pw.FontWeight.bold,
                              ),
                            ),
                            if (refStr.isNotEmpty)
                              pw.Text(
                                refStr,
                                textDirection: _textDir(refStr),
                                style: pw.TextStyle(
                                  fontSize: 32,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.grey800,
                                  fontStyle: pw.FontStyle.italic,
                                ),
                              ),
                          ],
                        ),
                        '${item['quantity'] ?? 0}',
                        currencyFormat.format(
                          (item['total_price'] as num?)?.toDouble() ?? 0.0,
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
    return input
        .toString()
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
