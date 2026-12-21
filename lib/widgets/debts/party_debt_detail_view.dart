import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/profile.dart';
import '../../services/debt_service.dart';
import '../../services/driver_permission_service.dart';
import '../../services/receipt_service.dart';
import '../../services/storage_service.dart';
import '../offline_banner.dart';
import '../record_payment_dialog.dart';

class PartyDebtDetailView extends StatefulWidget {
  final Profile party;
  final String partyType; // 'customer' or 'supplier'

  const PartyDebtDetailView({
    super.key,
    required this.party,
    required this.partyType,
  });

  @override
  State<PartyDebtDetailView> createState() => _PartyDebtDetailViewState();
}

class _PartyDebtDetailViewState extends State<PartyDebtDetailView> {
  final _debtService = DebtService();
  final _currencyFormat = NumberFormat.currency(
    locale: 'fr_DZ',
    symbol: 'DA',
    decimalDigits: 2,
  );
  final _dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');

  bool _hasAccess = false;
  bool _isAdmin = false;
  bool _isLoading = true;
  bool _isGeneratingPdf = false;
  String? _error;
  PartyDebtDetailsResult? _details;

  bool get _isCustomer => widget.partyType == 'customer';

  @override
  void initState() {
    super.initState();
    _checkRoleAndLoad();
  }

  void _checkRoleAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id ?? '';
    final role = (uid.isNotEmpty
            ? StorageService().getUserRoleForUser(uid)
            : null) ??
        StorageService().getUserRole() ??
        'customer';
    final allowed = role == 'admin' || role == 'driver';
    setState(() {
      _hasAccess = allowed;
      _isAdmin = role == 'admin';
      _isLoading = allowed;
    });
    if (allowed) {
      _loadInitial();
    }
  }

  Future<void> _loadInitial() async {
    final cached = await _debtService.getCachedPartyDebtDetails(
      partyId: widget.party.id,
      partyType: widget.partyType,
    );
    if (mounted && cached != null && _details == null) {
      setState(() {
        _details = cached;
        _isLoading = false;
      });
    }
    await _loadDetails();
  }

  Future<void> _loadDetails() async {
    if (!mounted) return;
    setState(() {
      _error = null;
      if (_details == null) _isLoading = true;
    });

    try {
      final result = await _debtService.getPartyDebtDetails(
        partyId: widget.party.id,
        partyType: widget.partyType,
      );
      if (!mounted) return;
      setState(() {
        _details = result;
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      final errMsg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _isLoading = false;
        _error = _details == null
            ? 'Impossible de charger les détails ($errMsg).'
            : 'Mode hors-ligne — affichage du solde et des factures en cache.';
      });
    }
  }

  Future<void> _callParty(String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'\s+'), '');
    final uri = Uri(scheme: 'tel', path: cleaned);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  List<DebtOpenRegister> get _scopedRegisters {
    final raw = _details?.openRegisters ?? const <DebtOpenRegister>[];
    if (_isAdmin) return raw;
    final uid = Supabase.instance.client.auth.currentUser?.id;
    return raw.where((r) => !r.isAdmin && r.driverId == uid).toList();
  }

  Future<void> _openFifoPaymentDialog() async {
    final partyItem = _details?.party;
    final currentDebt = partyItem?.totalDebt ?? widget.party.totalDebt;
    final name = partyItem?.name ?? cleanDebtPartyName(widget.party.name);
    final phone = partyItem?.phone ?? widget.party.phone;

    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => RecordPaymentDialog(
        partyId: widget.party.id,
        partyName: name,
        partyPhone: phone,
        partyType: widget.partyType,
        totalDebt: currentDebt,
        openRegisters: _scopedRegisters,
      ),
    );
    if (saved == true && mounted) {
      _loadDetails();
    }
  }

  Future<void> _openExclusivePaymentDialog(DebtOpenInvoice invoice) async {
    final partyItem = _details?.party;
    final currentDebt = partyItem?.totalDebt ?? widget.party.totalDebt;
    final name = partyItem?.name ?? cleanDebtPartyName(widget.party.name);
    final phone = partyItem?.phone ?? widget.party.phone;

    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => RecordPaymentDialog(
        partyId: widget.party.id,
        partyName: name,
        partyPhone: phone,
        partyType: widget.partyType,
        totalDebt: currentDebt,
        openRegisters: _scopedRegisters,
        exclusiveInvoice: invoice,
      ),
    );
    if (saved == true && mounted) {
      _loadDetails();
    }
  }

  Future<void> _sharePaymentReceipt(PartyPaymentHistoryItem pay) async {
    if (_isGeneratingPdf) return;
    setState(() => _isGeneratingPdf = true);
    try {
      final partyItem = _details?.party;
      final name = partyItem?.name ?? cleanDebtPartyName(widget.party.name);
      final phone = partyItem?.phone ?? widget.party.phone ?? '';
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: pay.docRef,
        profile: {
          'name': name,
          'phone': phone,
        },
        items: const [],
        totalAmount: 0,
        paidAmount: pay.amount,
        previousDebt: pay.debtBefore,
        exactDebtAfter: pay.debtAfter,
        paymentMethod: pay.paymentMethod,
        isDebtPaymentOnly: true,
        isSupplierReceipt: !_isCustomer,
        isCopy: true,
        parentTransactionId: pay.parentDocRef,
        allocationLabel: pay.imputationLabel,
      );
      await Share.shareXFiles(
        [XFile(pdfFile.path)],
        text: 'Reçu ${pay.docRef} — $name',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Erreur génération PDF : $e'),
          backgroundColor: const Color(0xFFDC2626),
        ),
      );
    } finally {
      if (mounted) setState(() => _isGeneratingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final partyItem = _details?.party;
    final partyName = partyItem?.name.isNotEmpty == true
        ? partyItem!.name
        : cleanDebtPartyName(widget.party.name);
    final actionColor = _isCustomer
        ? const Color(0xFF059669)
        : const Color(0xFFD97706);
    final primaryBtnText = _isCustomer
        ? 'Encaisser une créance (FIFO)'
        : 'Régler une dette (FIFO)';

    final canPayOrCollect = DriverPermissionService().hasPermission(
      _isCustomer
          ? DriverPermissionKeys.debtsCollectCustomer
          : DriverPermissionKeys.debtsPaySupplier,
    );

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF0F172A),
        elevation: 0,
        scrolledUnderElevation: 1,
        title: Text(
          partyName.isEmpty ? 'Détail Tiers' : partyName,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        actions: [
          if (_hasAccess)
            IconButton(
              tooltip: 'Actualiser',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _loadDetails,
            ),
        ],
      ),
      body: !_hasAccess
          ? const Center(
              child: Text(
                'Accès réservé au personnel autorisé.',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            )
          : Column(
              children: [
                OfflineBanner(isAdmin: _isAdmin, onReconnect: _loadDetails),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _loadDetails,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      children: [
                        _buildPartyHeaderCard(partyName),
                        if (_error != null) ...[
                          const SizedBox(height: 10),
                          _buildErrorBanner(),
                        ],
                        if (partyItem != null &&
                            partyItem.hasUnallocatedBalance) ...[
                          const SizedBox(height: 10),
                          _buildUnallocatedBanner(partyItem),
                        ],
                        const SizedBox(height: 18),
                        _buildSectionHeader(
                          'Factures ouvertes',
                          _details?.party.openInvoices.length ?? 0,
                        ),
                        const SizedBox(height: 8),
                        if (_isLoading && _details == null)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else if (_details == null ||
                            _details!.party.openInvoices.isEmpty)
                          _buildEmptyCard(
                            'Aucune facture impayée en cours',
                            Icons.check_circle_outline_rounded,
                          )
                        else
                          ..._details!.party.openInvoices
                              .map(_buildOpenInvoiceCard),
                        const SizedBox(height: 20),
                        _buildSectionHeader(
                          'Derniers paiements',
                          _details?.recentPayments.length ?? 0,
                        ),
                        const SizedBox(height: 8),
                        if (_details == null ||
                            _details!.recentPayments.isEmpty)
                          _buildEmptyCard(
                            'Aucun paiement récent enregistré',
                            Icons.history_rounded,
                          )
                        else
                          ..._details!.recentPayments
                              .map(_buildRecentPaymentCard),
                      ],
                    ),
                  ),
                ),
                if (canPayOrCollect)
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border(
                        top: BorderSide(color: Colors.grey.shade200),
                      ),
                    ),
                    child: SafeArea(
                      top: false,
                      child: SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: _openFifoPaymentDialog,
                          icon: Icon(
                            _isCustomer
                                ? Icons.south_west_rounded
                                : Icons.north_east_rounded,
                          ),
                          label: Text(
                            primaryBtnText,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: actionColor,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildPartyHeaderCard(String partyName) {
    final partyItem = _details?.party;
    final currentDebt = partyItem?.totalDebt ?? widget.party.totalDebt;
    final phone = partyItem?.phone ?? widget.party.phone;
    final address = partyItem?.address ?? widget.party.address;
    final wilaya = partyItem?.wilayaName;
    final fromCache = _details?.fromCache ?? false;
    final initials = partyItem?.initials ??
        (partyName.isEmpty
            ? '?'
            : partyName.substring(0, partyName.length >= 2 ? 2 : 1).toUpperCase());

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: Colors.white.withValues(alpha: 0.14),
                child: Text(
                  initials,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      partyName.isEmpty ? 'Tiers sans nom' : partyName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _isCustomer ? 'Client' : 'Fournisseur',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFE2E8F0),
                            ),
                          ),
                        ),
                        if (fromCache) ...[
                          const SizedBox(width: 6),
                          const Text(
                            '• En cache',
                            style: TextStyle(
                              fontSize: 11,
                              color: Color(0xFFFBBF24),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (phone != null && phone.trim().isNotEmpty)
                IconButton(
                  tooltip: 'Appeler $phone',
                  onPressed: () => _callParty(phone),
                  style: IconButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981).withValues(alpha: 0.2),
                    foregroundColor: const Color(0xFF34D399),
                  ),
                  icon: const Icon(Icons.phone_rounded, size: 20),
                ),
            ],
          ),
          if ((phone != null && phone.trim().isNotEmpty) ||
              (address != null && address.trim().isNotEmpty) ||
              (wilaya != null && wilaya.isNotEmpty)) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                if (phone != null && phone.trim().isNotEmpty)
                  Text(
                    phone.trim(),
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFCBD5E1),
                    ),
                  ),
                if (wilaya != null && wilaya.isNotEmpty)
                  Text(
                    '• $wilaya',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFCBD5E1),
                    ),
                  ),
                if (address != null && address.trim().isNotEmpty)
                  Text(
                    '• ${address.trim()}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
              ],
            ),
          ],
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Divider(color: Color(0xFF334155), height: 1),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _isCustomer ? 'CRÉANCE TOTALE' : 'DETTE TOTALE',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _currencyFormat.format(currentDebt),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: currentDebt < 0
                          ? const Color(0xFF34D399)
                          : (currentDebt > 0
                              ? const Color(0xFFFCA5A5)
                              : Colors.white),
                    ),
                  ),
                ],
              ),
              if (partyItem != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text(
                      'FACTURES OUVERTES',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF94A3B8),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _currencyFormat.format(
                        partyItem.reconciledOpenInvoicesTotal,
                      ),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: Color(0xFFDC2626), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnallocatedBanner(DebtPartyItem item) {
    final diff = item.unallocatedBalance;
    final label = diff > 0
        ? 'Solde reporté / hors factures : +${_currencyFormat.format(diff)}'
        : 'Crédit / avance non imputée : ${_currencyFormat.format(diff)}';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFEEF2FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFC7D2FE)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: Color(0xFF4338CA),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$label (inclus dans le solde global).',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFF312E81),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, int count) {
    return Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: Color(0xFF0F172A),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: const Color(0xFFE2E8F0),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '$count',
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Color(0xFF334155),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyCard(String message, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF94A3B8)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF64748B),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOpenInvoiceCard(DebtOpenInvoice inv) {
    final isOverdue = inv.ageDays > 30;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  inv.docRef,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: isOverdue
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${inv.ageDays} j',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: isOverdue
                        ? const Color(0xFFB91C1C)
                        : const Color(0xFF92400E),
                  ),
                ),
              ),
              const Spacer(),
              Text(
                _currencyFormat.format(inv.remainingAmount),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFFDC2626),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${_dateTimeFormat.format(inv.createdAt)} • ${inv.driverName}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF64748B),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total: ${_currencyFormat.format(inv.totalAmount)} • Payé: ${_currencyFormat.format(inv.amountPaid)}',
                style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
              ),
              if (DriverPermissionService().hasPermission(
                _isCustomer
                    ? DriverPermissionKeys.debtsCollectCustomer
                    : DriverPermissionKeys.debtsPaySupplier,
              ))
                TextButton.icon(
                  onPressed: () => _openExclusivePaymentDialog(inv),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: const Text(
                    'Paiement Exclusif',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF4F46E5),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRecentPaymentCard(PartyPaymentHistoryItem pay) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.receipt_long_rounded,
              size: 18,
              color: Color(0xFF059669),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      pay.docRef,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: pay.isExclusive
                            ? const Color(0xFFEEF2FF)
                            : const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        pay.imputationLabel,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: pay.isExclusive
                              ? const Color(0xFF4338CA)
                              : const Color(0xFF334155),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${_dateTimeFormat.format(pay.createdAt)} • ${pay.paymentMethod} • ${pay.driverName}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Solde: ${_currencyFormat.format(pay.debtBefore)} → ${_currencyFormat.format(pay.debtAfter)}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF475569),
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                _currencyFormat.format(pay.amount),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  color: Color(0xFF059669),
                ),
              ),
              IconButton(
                tooltip: 'Partager reçu PDF',
                onPressed: _isGeneratingPdf
                    ? null
                    : () => _sharePaymentReceipt(pay),
                icon: const Icon(
                  Icons.picture_as_pdf_outlined,
                  size: 19,
                  color: Color(0xFF4F46E5),
                ),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
