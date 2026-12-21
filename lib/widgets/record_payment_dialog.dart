import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/debt_service.dart';
import '../services/driver_permission_service.dart';
import '../services/receipt_service.dart';
import '../services/storage_service.dart';

class RecordPaymentDialog extends StatefulWidget {
  final String partyId;
  final String partyName;
  final String? partyPhone;
  final String partyType; // 'customer' or 'supplier'
  final double totalDebt;
  final List<DebtOpenRegister>? openRegisters;
  final DebtOpenInvoice? exclusiveInvoice;
  final VoidCallback? onSuccess;

  const RecordPaymentDialog({
    super.key,
    required this.partyId,
    required this.partyName,
    this.partyPhone,
    required this.partyType,
    required this.totalDebt,
    this.openRegisters,
    this.exclusiveInvoice,
    this.onSuccess,
  });

  @override
  State<RecordPaymentDialog> createState() => _RecordPaymentDialogState();
}

class _RecordPaymentDialogState extends State<RecordPaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _discountController = TextEditingController(text: '0');
  final _notesController = TextEditingController();
  final _debtService = DebtService();
  final _currencyFormat = NumberFormat.currency(
    locale: 'fr_DZ',
    symbol: 'DA',
    decimalDigits: 2,
  );

  static const List<String> _paymentMethods = [
    'Espèces',
    'Chèque',
    'Virement',
    'Autre',
  ];

  String _selectedMethod = 'Espèces';
  String? _selectedRegisterId;
  List<DebtOpenRegister> _registers = [];
  bool _loadingRegisters = false;
  bool _sharePdfAfterSave = false;
  bool _isLoading = false;

  bool get _isCustomer => widget.partyType == 'customer';
  bool get _isExclusive => widget.exclusiveInvoice != null;
  double get _defaultTargetAmount => _isExclusive
      ? widget.exclusiveInvoice!.remainingAmount
      : (widget.totalDebt > 0 ? widget.totalDebt : 0.0);

  bool get _isAdmin {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    return uid != null && StorageService().getUserRoleForUser(uid) == 'admin';
  }

  List<DebtOpenRegister> _scopeRegisters(List<DebtOpenRegister> raw) {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (_isAdmin) return raw;
    return raw.where((r) => !r.isAdmin && r.driverId == uid).toList();
  }

  @override
  void initState() {
    super.initState();
    if (_defaultTargetAmount > 0) {
      _amountController.text = _defaultTargetAmount.toStringAsFixed(2);
    }
    if (widget.openRegisters != null) {
      _registers = _scopeRegisters(widget.openRegisters!);
      _pickDefaultRegister();
    } else {
      _fetchOpenRegisters();
    }
  }

  void _pickDefaultRegister() {
    if (_registers.isEmpty) {
      _selectedRegisterId = null;
      return;
    }
    final currentUserId = Supabase.instance.client.auth.currentUser?.id;
    final ownDriver = _registers.where(
      (r) => !r.isAdmin && r.driverId == currentUserId,
    );
    if (ownDriver.isNotEmpty) {
      _selectedRegisterId = ownDriver.first.id;
      return;
    }
    if (_isAdmin) {
      final adminReg = _registers.where((r) => r.isAdmin);
      _selectedRegisterId = adminReg.isNotEmpty
          ? adminReg.first.id
          : _registers.first.id;
    } else {
      _selectedRegisterId = null;
    }
  }

  Future<void> _fetchOpenRegisters() async {
    setState(() => _loadingRegisters = true);
    try {
      final details = await _debtService.getPartyDebtDetails(
        partyId: widget.partyId,
        partyType: widget.partyType,
      );
      if (!mounted) return;
      setState(() {
        _registers = _scopeRegisters(details.openRegisters);
        _pickDefaultRegister();
      });
    } catch (_) {
      // Handled smoothly on submit if cash is selected
    } finally {
      if (mounted) setState(() => _loadingRegisters = false);
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _discountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  DebtOpenRegister? get _selectedRegister {
    if (_selectedRegisterId == null) return null;
    for (final reg in _registers) {
      if (reg.id == _selectedRegisterId) return reg;
    }
    return null;
  }

  double _parseField(TextEditingController c) {
    final raw = c.text.trim().replaceAll(' ', '').replaceAll(',', '.');
    if (raw.isEmpty) return 0.0;
    return double.tryParse(raw) ?? -1.0;
  }

  Future<bool> _confirmOverpayment(double totalSettled) async {
    final excess = totalSettled - widget.totalDebt;
    final creditLabel = _isCustomer
        ? 'un solde créditeur (avance client)'
        : 'une avance fournisseur';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Montant supérieur au solde',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Le total imputé (${_currencyFormat.format(totalSettled)}) dépasse le solde dû (${_currencyFormat.format(widget.totalDebt)}) de ${_currencyFormat.format(excess)}.',
            ),
            const SizedBox(height: 10),
            Text(
              'Confirmer enregistrera $creditLabel de -${_currencyFormat.format(excess)} sur le compte de ${cleanDebtPartyName(widget.partyName)}.',
              style: const TextStyle(color: Color(0xFF475569), fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Corriger'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD97706),
              foregroundColor: Colors.white,
            ),
            child: const Text('Confirmer l\'avance'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final amount = _parseField(_amountController);
    final discount = _isExclusive ? 0.0 : _parseField(_discountController);

    if (amount < 0 || discount < 0) {
      _showSnack(
        'Le montant et la remise ne peuvent pas être négatifs.',
        isError: true,
      );
      return;
    }

    if (amount <= 0 && discount <= 0) {
      _showSnack(
        'Veuillez saisir un montant payé ou une remise supérieure à zéro.',
        isError: true,
      );
      return;
    }

    if (_isExclusive && amount <= 0) {
      _showSnack(
        'Un paiement exclusif requiert un montant supérieur à zéro.',
        isError: true,
      );
      return;
    }

    final totalSettled = ((amount + discount) * 100).roundToDouble() / 100;

    if (_selectedMethod == 'Espèces' && amount > 0) {
      final reg = _selectedRegister;
      if (reg == null) {
        _showSnack(
          'Aucune caisse ouverte sélectionnée pour un règlement en espèces.',
          isError: true,
        );
        return;
      }
      if (!_isCustomer && amount > reg.currentBalance + 0.001) {
        _showSnack(
          'Solde caisse insuffisant (${_currencyFormat.format(reg.currentBalance)} disponibles dans ${reg.shortLabel}).',
          isError: true,
        );
        return;
      }
    }

    if (!_isExclusive && totalSettled > widget.totalDebt + 0.009) {
      final proceed = await _confirmOverpayment(totalSettled);
      if (!proceed || !mounted) return;
    }

    setState(() => _isLoading = true);

    try {
      final userId = Supabase.instance.client.auth.currentUser?.id ?? '';
      if (userId.isEmpty) {
        throw Exception('Session utilisateur expirée.');
      }

      final notesText = _notesController.text.trim();
      final DebtPaymentResult result;

      if (_isExclusive) {
        result = await _debtService.executeExclusivePayment(
          partyType: widget.partyType,
          transactionId: widget.exclusiveInvoice!.id,
          amount: amount,
          paymentMethod: _selectedMethod,
          userId: userId,
          reason: notesText.isEmpty
              ? 'Paiement exclusif ${widget.exclusiveInvoice!.docRef}'
              : notesText,
          registerId: _selectedMethod == 'Espèces' && amount > 0
              ? _selectedRegisterId
              : null,
        );
      } else {
        result = await _debtService.recordPaymentDetailed(
          partyId: widget.partyId,
          partyType: widget.partyType,
          paymentAmount: amount,
          discount: discount,
          paymentMethod: amount == 0 && discount > 0
              ? 'Remise'
              : _selectedMethod,
          notes: notesText.isEmpty ? null : notesText,
          driverId: userId,
          registerId: _selectedMethod == 'Espèces' && amount > 0
              ? _selectedRegisterId
              : null,
        );
      }

      if (_sharePdfAfterSave) {
        final displayId = result.transactionId.length >= 8
            ? result.transactionId.substring(0, 8).toUpperCase()
            : result.transactionId;
        final pdfFile = await ReceiptService.generateReceipt(
          orderId: displayId.isEmpty ? 'PAIEMENT' : displayId,
          profile: {
            'name': cleanDebtPartyName(widget.partyName),
            'phone': widget.partyPhone ?? '',
          },
          items: const [],
          totalAmount: 0,
          paidAmount: amount,
          discount: discount,
          previousDebt: result.oldDebt,
          exactDebtAfter: result.newDebt,
          paymentMethod: amount == 0 && discount > 0
              ? 'Remise'
              : _selectedMethod,
          isDebtPaymentOnly: true,
          isSupplierReceipt: !_isCustomer,
          parentTransactionId: _isExclusive
              ? widget.exclusiveInvoice!.docRef
              : null,
          allocationLabel: _isExclusive
              ? 'Exclusif ${widget.exclusiveInvoice!.docRef}'
              : (discount > 0 && amount == 0
                    ? 'Remise de règlement (FIFO)'
                    : 'Imputation FIFO'),
        );
        await Share.shareXFiles(
          [XFile(pdfFile.path)],
          text: _isCustomer
              ? 'Reçu encaissement client #$displayId'
              : 'Reçu règlement fournisseur #$displayId',
        );
      }

      if (!mounted) return;
      _showSnack(
        discount > 0 && amount == 0
            ? 'Remise de règlement enregistrée (${_currencyFormat.format(discount)}).'
            : (_isCustomer
                  ? 'Encaissement enregistré (${_currencyFormat.format(totalSettled)}).'
                  : 'Règlement fournisseur enregistré (${_currencyFormat.format(totalSettled)}).'),
        isError: false,
      );
      widget.onSuccess?.call();
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      final cleanErr = e.toString().replaceFirst('Exception: ', '');
      _showSnack(cleanErr, isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showSnack(String message, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError
            ? const Color(0xFFDC2626)
            : const Color(0xFF059669),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accentColor = _isCustomer
        ? const Color(0xFF059669)
        : const Color(0xFFD97706);
    final title = _isExclusive
        ? 'Paiement Exclusif ${widget.exclusiveInvoice!.docRef}'
        : (_isCustomer ? 'Encaisser une créance' : 'Régler une dette');

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              _isCustomer ? Icons.south_west_rounded : Icons.north_east_rounded,
              color: accentColor,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Party & Balance banner
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cleanDebtPartyName(widget.partyName),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _isExclusive ? 'Reste facture' : 'Solde actuel',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF64748B),
                          ),
                        ),
                        Text(
                          _currencyFormat.format(
                            _isExclusive
                                ? widget.exclusiveInvoice!.remainingAmount
                                : widget.totalDebt,
                          ),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: widget.totalDebt < 0
                                ? const Color(0xFF059669)
                                : const Color(0xFFDC2626),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Amount Input
              TextFormField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Montant payé (DA)',
                  suffixText: 'DA',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                validator: (value) {
                  final raw = (value ?? '')
                      .trim()
                      .replaceAll(' ', '')
                      .replaceAll(',', '.');
                  final parsed = raw.isEmpty ? 0.0 : double.tryParse(raw);
                  if (parsed == null || parsed < 0) {
                    return 'Montant invalide';
                  }
                  final disc = _isExclusive ? 0.0 : _parseField(_discountController);
                  if (disc < 0) return null;
                  if (parsed <= 0 && disc <= 0) {
                    return 'Saisir un montant ou une remise > 0';
                  }
                  if (_isExclusive &&
                      parsed >
                          widget.exclusiveInvoice!.remainingAmount + 0.01) {
                    return 'Dépasse le reste (${_currencyFormat.format(widget.exclusiveInvoice!.remainingAmount)})';
                  }
                  return null;
                },
              ),
              if (!_isExclusive &&
                  DriverPermissionService().hasPermission(
                    DriverPermissionKeys.debtsApplyDiscount,
                  )) ...[
                const SizedBox(height: 12),
                TextFormField(
                  controller: _discountController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Remise de règlement (DA)',
                    helperText: 'Laisser Montant à 0 pour remise seule',
                    suffixText: 'DA',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  validator: (value) {
                    final raw = (value ?? '')
                        .trim()
                        .replaceAll(' ', '')
                        .replaceAll(',', '.');
                    final parsed = raw.isEmpty ? 0.0 : double.tryParse(raw);
                    if (parsed == null || parsed < 0) {
                      return 'Remise invalide';
                    }
                    return null;
                  },
                ),
              ],
              if (_defaultTargetAmount > 0) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    ActionChip(
                      label: Text(
                        'Solder (${_currencyFormat.format(_defaultTargetAmount)})',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onPressed: () {
                        _amountController.text =
                            _defaultTargetAmount.toStringAsFixed(2);
                        _discountController.text = '0';
                      },
                    ),
                    if (!_isExclusive)
                      ActionChip(
                        label: const Text(
                          '100% Remise',
                          style: TextStyle(fontSize: 12),
                        ),
                        onPressed: () {
                          _amountController.text = '0';
                          _discountController.text =
                              _defaultTargetAmount.toStringAsFixed(2);
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 14),

              // Payment Method
              const Text(
                'Mode de règlement',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF475569),
                ),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                initialValue: _selectedMethod,
                decoration: InputDecoration(
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
                items: _paymentMethods
                    .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _selectedMethod = val);
                },
              ),

              // Cash register selector when Espèces
              if (_selectedMethod == 'Espèces') ...[
                const SizedBox(height: 12),
                const Text(
                  'Caisse cible',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF475569),
                  ),
                ),
                const SizedBox(height: 6),
                if (_loadingRegisters)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(minHeight: 2),
                  )
                else if (_registers.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFECACA)),
                    ),
                    child: const Text(
                      'Aucune caisse ouverte trouvée. Ouvrez une caisse ou choisissez Virement / Chèque.',
                      style: TextStyle(fontSize: 12, color: Color(0xFFB91C1C)),
                    ),
                  )
                else
                  DropdownButtonFormField<String>(
                    initialValue: _selectedRegisterId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                    ),
                    items: _registers
                        .map(
                          (reg) => DropdownMenuItem<String>(
                            value: reg.id,
                            child: Text(
                              '${reg.shortLabel} • ${_currencyFormat.format(reg.currentBalance)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) =>
                        setState(() => _selectedRegisterId = val),
                  ),
              ],

              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: _isExclusive
                      ? 'Motif / Référence (optionnel)'
                      : 'Notes / Référence bordereau (optionnel)',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _sharePdfAfterSave,
                onChanged: (v) =>
                    setState(() => _sharePdfAfterSave = v ?? false),
                title: const Text(
                  'Partager le reçu PDF après validation',
                  style: TextStyle(fontSize: 13, color: Color(0xFF334155)),
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      actions: [
        TextButton(
          onPressed: _isLoading ? null : () => Navigator.pop(context, false),
          child: const Text('Annuler'),
        ),
        ElevatedButton.icon(
          onPressed: _isLoading ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: accentColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          icon: _isLoading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check_circle_outline_rounded, size: 18),
          label: Text(_isLoading ? 'Enregistrement...' : 'Valider'),
        ),
      ],
    );
  }
}
