import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'admin_dashboard_service.dart';
import 'connectivity_service.dart';
import 'financial_service.dart';
import 'persistent_cache_service.dart';

class ExecutivePdfService {
  ExecutivePdfService._();

  static const PdfColor _slate900 = PdfColor.fromInt(0xFF0F172A);
  static const PdfColor _slate800 = PdfColor.fromInt(0xFF1E293B);
  static const PdfColor _slate600 = PdfColor.fromInt(0xFF475569);
  static const PdfColor _slate100 = PdfColor.fromInt(0xFFF1F5F9);
  static const PdfColor _slate200 = PdfColor.fromInt(0xFFE2E8F0);
  static const PdfColor _indigo600 = PdfColor.fromInt(0xFF4F46E5);
  static const PdfColor _emerald600 = PdfColor.fromInt(0xFF059669);
  static const PdfColor _crimson600 = PdfColor.fromInt(0xFFDC2626);
  static const PdfColor _amber600 = PdfColor.fromInt(0xFFD97706);

  static String _latin1Safe(String? input) {
    if (input == null || input.isEmpty) return '';
    return input
        .replaceAll('’', '\'')
        .replaceAll('‘', '\'')
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll('—', '-')
        .replaceAll('–', '-')
        .replaceAll('•', '-')
        .replaceAll('€', 'EUR')
        .replaceAll('\u00A0', ' ')
        .trim();
  }

  static Future<Map<String, String>> _loadCompanyInfo() async {
    final cache = PersistentCacheService();
    const cacheKey = 'company_settings_pdf_header';
    try {
      if (await ConnectivityService().isConnected()) {
        final row = await Supabase.instance.client
            .from('company_settings')
            .select('company_name, address, phone, email, nif, nis, rc, ai')
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 4));
        if (row != null) {
          final clean = {
            'company_name': row['company_name']?.toString() ?? 'CONNECT ERP',
            'address': row['address']?.toString() ?? '',
            'phone': row['phone']?.toString() ?? '',
            'email': row['email']?.toString() ?? '',
            'nif': row['nif']?.toString() ?? '',
            'nis': row['nis']?.toString() ?? '',
            'rc': row['rc']?.toString() ?? '',
            'ai': row['ai']?.toString() ?? '',
          };
          await cache.setCache(cacheKey, clean);
          return clean;
        }
      }
    } catch (e) {
      debugPrint('ExecutivePdfService company_settings fallback: $e');
    }

    try {
      final cached = await cache.getCache(cacheKey);
      if (cached is Map) {
        return cached.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
      }
    } catch (_) {}

    return const {'company_name': 'CONNECT ERP'};
  }

  static Future<File> generateProfitLossExecutivePdf({
    required ProfitLossReport report,
    required AdminDashboardWorkspace workspace,
    required String periodLabel,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    String logoSvg = '';
    try {
      logoSvg = await rootBundle.loadString('assets/logo/app_icon.svg');
    } catch (_) {}

    final company = await _loadCompanyInfo();

    final payload = {
      'company': company,
      'logoSvg': logoSvg,
      'periodLabel': periodLabel,
      'startYmd': DateFormat('dd/MM/yyyy').format(startDate),
      'endYmd': DateFormat('dd/MM/yyyy').format(endDate),
      'generatedAt': DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now()),
      // P&L figures
      'grossSales': report.revenue.grossSales,
      'salesReturns': report.revenue.salesReturns,
      'netSales': report.revenue.netSales,
      'customerReturnFees': report.revenue.customerReturnFees,
      'inventoryGains': report.revenue.inventoryGains,
      'otherIncome': report.revenue.otherIncome,
      'totalRevenue': report.revenue.totalRevenue,
      'grossCogs': report.cogs.grossCogs,
      'returnsCogs': report.cogs.returnsCogs,
      'cogsVariance': report.cogs.cogsVariance,
      'netCogs': report.cogs.netCogs,
      'grossProfit': report.summary.grossProfit,
      'operatingExpenses': report.expenses.operatingExpenses,
      'inventoryLosses': report.expenses.inventoryLosses,
      'supplierReturnVariances': report.expenses.supplierReturnVariances,
      'totalExpenses': report.expenses.totalExpenses,
      'netProfit': report.summary.netProfit,
      // Balance sheet & commercial summary
      'purchasesGross': workspace.purchases.brut,
      'purchasesReturns': workspace.purchases.retours,
      'purchasesNet': workspace.purchases.net,
      'purchasesPaid': workspace.purchases.paye,
      'purchasesRemaining': workspace.purchases.resteAPayer,
      'purchasesCount': workspace.purchases.nbFactures,
      'salesCount': workspace.sales.nbFactures,
      'salesCollected': workspace.sales.encaisse,
      'customerDebts': workspace.customerDebts,
      'supplierDebts': workspace.supplierDebts,
      'stockValue': workspace.stockValue,
      'liquidity': workspace.liquidity,
    };

    final bytes = await compute(_buildPdfBytes, payload);
    final dir = await getTemporaryDirectory();
    final safeStart = DateFormat('yyyyMMdd').format(startDate);
    final safeEnd = DateFormat('yyyyMMdd').format(endDate);
    final file = File('${dir.path}/rapport_financier_${safeStart}_$safeEnd.pdf');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  static Future<Uint8List> _buildPdfBytes(Map<String, dynamic> d) async {
    final doc = pw.Document(
      title: 'Rapport Financier Executif (P&L FIFO)',
      author: _latin1Safe(d['company']['company_name']?.toString()),
    );

    final numFmt = NumberFormat('#,##0.00', 'fr_FR');
    String fmtDa(num v) => '${_latin1Safe(numFmt.format(v))} DA';

    final company = Map<String, dynamic>.from(d['company'] as Map);
    final logoSvg = d['logoSvg']?.toString() ?? '';
    final companyName =
        _latin1Safe(company['company_name']?.toString() ?? 'CONNECT ERP');
    final address = _latin1Safe(company['address']?.toString());
    final phone = _latin1Safe(company['phone']?.toString());
    final rc = _latin1Safe(company['rc']?.toString());
    final nif = _latin1Safe(company['nif']?.toString());

    final double netProfit = (d['netProfit'] as num).toDouble();
    final double netSales = (d['netSales'] as num).toDouble();
    final double grossProfit = (d['grossProfit'] as num).toDouble();
    final double totalExpenses = (d['totalExpenses'] as num).toDouble();

    final legalParts = <String>[
      if (rc.isNotEmpty) 'RC: $rc',
      if (nif.isNotEmpty) 'NIF: $nif',
      if (phone.isNotEmpty) 'Tel: $phone',
    ];

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 32),
        footer: (ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 10),
          padding: const pw.EdgeInsets.only(top: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _slate200, width: 0.7)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                _latin1Safe(
                  '$companyName - Document confidentiel (Africa/Algiers)',
                ),
                style: const pw.TextStyle(fontSize: 8, color: _slate600),
              ),
              pw.Text(
                'Page ${ctx.pageNumber} / ${ctx.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: _slate600),
              ),
            ],
          ),
        ),
        build: (ctx) => [
          // Top Slate Executive Header
          pw.Container(
            padding: const pw.EdgeInsets.all(18),
            decoration: pw.BoxDecoration(
              color: _slate900,
              borderRadius: pw.BorderRadius.circular(10),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        if (logoSvg.isNotEmpty) ...[
                          pw.Container(
                            width: 38,
                            height: 38,
                            padding: const pw.EdgeInsets.all(4),
                            decoration: pw.BoxDecoration(
                              color: PdfColors.white,
                              borderRadius: pw.BorderRadius.circular(8),
                            ),
                            child: pw.SvgImage(svg: logoSvg),
                          ),
                          pw.SizedBox(width: 10),
                        ],
                        pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              companyName,
                              style: pw.TextStyle(
                                fontSize: 15,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.white,
                              ),
                            ),
                            if (address.isNotEmpty)
                              pw.Text(
                                address,
                                style: const pw.TextStyle(
                                  fontSize: 8.5,
                                  color: PdfColor.fromInt(0xFF94A3B8),
                                ),
                              ),
                            if (legalParts.isNotEmpty)
                              pw.Text(
                                legalParts.join(' | '),
                                style: const pw.TextStyle(
                                  fontSize: 8,
                                  color: PdfColor.fromInt(0xFF94A3B8),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        pw.Text(
                          'RAPPORT EXÉCUTIF P&L (FIFO)',
                          style: pw.TextStyle(
                            fontSize: 11,
                            fontWeight: pw.FontWeight.bold,
                            color: const PdfColor.fromInt(0xFFC7D2FE),
                          ),
                        ),
                        pw.SizedBox(height: 3),
                        pw.Text(
                          _latin1Safe(
                            'Période : ${d['periodLabel']} (${d['startYmd']} - ${d['endYmd']})',
                          ),
                          style: const pw.TextStyle(
                            fontSize: 8.5,
                            color: PdfColors.white,
                          ),
                        ),
                        pw.Text(
                          _latin1Safe('Généré le ${d['generatedAt']}'),
                          style: const pw.TextStyle(
                            fontSize: 7.5,
                            color: PdfColor.fromInt(0xFF94A3B8),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                pw.SizedBox(height: 14),
                pw.Row(
                  children: [
                    _pdfHeroKpi(
                      'RÉSULTAT NET FIFO',
                      fmtDa(netProfit),
                      netProfit >= 0
                          ? const PdfColor.fromInt(0xFF34D399)
                          : const PdfColor.fromInt(0xFFFCA5A5),
                    ),
                    pw.SizedBox(width: 8),
                    _pdfHeroKpi('VENTES NETTES', fmtDa(netSales), PdfColors.white),
                    pw.SizedBox(width: 8),
                    _pdfHeroKpi(
                      'MARGE BRUTE FIFO',
                      fmtDa(grossProfit),
                      grossProfit >= 0
                          ? const PdfColor.fromInt(0xFF34D399)
                          : const PdfColor.fromInt(0xFFFCA5A5),
                    ),
                    pw.SizedBox(width: 8),
                    _pdfHeroKpi(
                      'CHARGES TOTALES',
                      fmtDa(totalExpenses),
                      const PdfColor.fromInt(0xFFFCA5A5),
                    ),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // Section 1 + Section 2 side by side
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _pdfSection(
                  '1. Revenus & Chiffre d\'Affaires',
                  _emerald600,
                  [
                    _pdfRow('Ventes brutes (${d['salesCount']} fact.)',
                        fmtDa((d['grossSales'] as num))),
                    _pdfRow('Avoirs clients (retours)',
                        '-${fmtDa((d['salesReturns'] as num))}',
                        valueColor: _crimson600),
                    _pdfRow('Ventes nettes', fmtDa(netSales), isBold: true),
                    _pdfRow('Frais / écarts retours clients',
                        fmtDa((d['customerReturnFees'] as num))),
                    _pdfRow('Surplus d\'inventaire (+)',
                        fmtDa((d['inventoryGains'] as num))),
                    _pdfRow('Autres revenus', fmtDa((d['otherIncome'] as num))),
                    _pdfRow('Total revenus',
                        fmtDa((d['totalRevenue'] as num)),
                        isBold: true, isHighlighted: true),
                  ],
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: _pdfSection(
                  '2. Coût des Marchandises (FIFO)',
                  _indigo600,
                  [
                    _pdfRow('Coût brut FIFO des ventes',
                        fmtDa((d['grossCogs'] as num))),
                    _pdfRow('Coût retourné en stock',
                        '-${fmtDa((d['returnsCogs'] as num))}',
                        valueColor: _emerald600),
                    _pdfRow('Ajustement écart FIFO (déficits)',
                        fmtDa((d['cogsVariance'] as num))),
                    _pdfRow('Coût net FIFO (Net COGS)',
                        fmtDa((d['netCogs'] as num)),
                        isBold: true),
                    _pdfRow(
                      'Marge Brute FIFO',
                      fmtDa(grossProfit),
                      isBold: true,
                      isHighlighted: true,
                      valueColor: grossProfit >= 0 ? _emerald600 : _crimson600,
                    ),
                    _pdfRow(
                      'Taux de marge brute',
                      netSales > 0
                          ? '${((grossProfit / netSales) * 100).toStringAsFixed(1)} %'
                          : '0.0 %',
                    ),
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 12),

          // Section 3 + Section 4 side by side
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: _pdfSection(
                  '3. Charges & Pertes d\'Exploitation',
                  _crimson600,
                  [
                    _pdfRow('Dépenses d\'exploitation (Caisse)',
                        fmtDa((d['operatingExpenses'] as num))),
                    _pdfRow('Pertes d\'inventaire (-)',
                        fmtDa((d['inventoryLosses'] as num))),
                    _pdfRow('Écarts retours fournisseurs',
                        fmtDa((d['supplierReturnVariances'] as num))),
                    _pdfRow('Total des charges', fmtDa(totalExpenses),
                        isBold: true, isHighlighted: true, valueColor: _crimson600),
                    _pdfRow(
                      'RÉSULTAT NET FIFO',
                      fmtDa(netProfit),
                      isBold: true,
                      isHighlighted: true,
                      valueColor: netProfit >= 0 ? _emerald600 : _crimson600,
                    ),
                  ],
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Expanded(
                child: _pdfSection(
                  '4. Achats, Trésorerie & Bilan Actuel',
                  _amber600,
                  [
                    _pdfRow(
                        'Achats nets période (${d['purchasesCount']} bon(s))',
                        fmtDa((d['purchasesNet'] as num))),
                    _pdfRow('Achats réglés / Impayés',
                        '${fmtDa((d['purchasesPaid'] as num))} / ${fmtDa((d['purchasesRemaining'] as num))}'),
                    _pdfRow('Encaissements ventes (période)',
                        fmtDa((d['salesCollected'] as num))),
                    _pdfRow('Créances Clients (total actuel)',
                        fmtDa((d['customerDebts'] as num)),
                        valueColor: _crimson600),
                    _pdfRow('Dettes Fournisseurs (total actuel)',
                        fmtDa((d['supplierDebts'] as num)),
                        valueColor: _amber600),
                    _pdfRow('Valeur Stock FIFO (coût actuel)',
                        fmtDa((d['stockValue'] as num)),
                        isBold: true, valueColor: _indigo600),
                    _pdfRow('Liquidité caisses ouvertes',
                        fmtDa((d['liquidity'] as num)),
                        isBold: true),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.Widget _pdfHeroKpi(String label, String value, PdfColor valueColor) {
    return pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: pw.BoxDecoration(
          color: _slate800,
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              _latin1Safe(label),
              style: const pw.TextStyle(
                fontSize: 7,
                color: PdfColor.fromInt(0xFF94A3B8),
              ),
            ),
            pw.SizedBox(height: 3),
            pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              child: pw.Text(
                _latin1Safe(value),
                style: pw.TextStyle(
                  fontSize: 10,
                  fontWeight: pw.FontWeight.bold,
                  color: valueColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static pw.Widget _pdfSection(
    String title,
    PdfColor accent,
    List<pw.Widget> rows,
  ) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: _slate200, width: 0.8),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: const pw.BoxDecoration(
              color: _slate100,
              borderRadius: pw.BorderRadius.vertical(top: pw.Radius.circular(8)),
            ),
            child: pw.Text(
              _latin1Safe(title),
              style: pw.TextStyle(
                fontSize: 9.5,
                fontWeight: pw.FontWeight.bold,
                color: accent,
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.all(10),
            child: pw.Column(children: rows),
          ),
        ],
      ),
    );
  }

  static pw.Widget _pdfRow(
    String label,
    String value, {
    bool isBold = false,
    bool isHighlighted = false,
    PdfColor? valueColor,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 3.5, horizontal: 4),
      decoration: isHighlighted
          ? pw.BoxDecoration(
              color: _slate100,
              borderRadius: pw.BorderRadius.circular(4),
            )
          : null,
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Text(
              _latin1Safe(label),
              style: pw.TextStyle(
                fontSize: isBold ? 8.5 : 8,
                fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: _slate800,
              ),
            ),
          ),
          pw.SizedBox(width: 6),
          pw.Text(
            _latin1Safe(value),
            style: pw.TextStyle(
              fontSize: isBold ? 8.5 : 8,
              fontWeight: pw.FontWeight.bold,
              color: valueColor ?? _slate900,
            ),
          ),
        ],
      ),
    );
  }
}
