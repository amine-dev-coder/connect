import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n/app_localizations.dart';
import '../models/supplier.dart';
import '../services/supplier_service.dart';
import '../services/receipt_service.dart';
import '../services/cash_register_service.dart';
import '../services/transaction_service.dart';
import '../utils/formatters.dart';

class PaySupplierDialog extends StatefulWidget {
  const PaySupplierDialog({super.key});

  @override
  State<PaySupplierDialog> createState() => _PaySupplierDialogState();
}

class _PaySupplierDialogState extends State<PaySupplierDialog> {
  Supplier? _selectedSupplier;
  double _currentDebt = 0;
  double _cashBalance = 0;
  bool _isLoadingDebt = false;
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _discountController = TextEditingController();
  bool _isProcessing = false;
  String _selectedPaymentMethod = 'cash';

  final _supplierService = SupplierService();
  final _cashService = CashRegisterService();

  @override
  void initState() {
    super.initState();
    _fetchCashBalance();
  }

  Future<void> _fetchCashBalance() async {
    final register = await _cashService.getActiveRegister();
    if (mounted) {
      setState(() {
        _cashBalance = register?.expectedBalance ?? 0.0;
      });
    }
  }

  StreamSubscription? _debtSubscription;

  Future<void> _fetchDebt(String supplierId) async {
    if (!mounted) return;
    setState(() => _isLoadingDebt = true);

    // Initial fetch
    try {
      final debt = await _supplierService.getDebt(supplierId);
      if (mounted) {
        setState(() {
          _currentDebt = debt;
          _isLoadingDebt = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching initial debt: $e');
    }

    // Subscribe for realtime updates
    _debtSubscription?.cancel();
    _debtSubscription = _supplierService.getSupplierStream(supplierId).listen((
      s,
    ) {
      if (mounted) {
        setState(() {
          _currentDebt = s.totalDebt;
          _isLoadingDebt = false;
        });
      }
    }, onError: (e) => debugPrint('Realtime debt stream error: $e'));
  }

  @override
  void dispose() {
    _debtSubscription?.cancel();
    _amountController.dispose();
    _discountController.dispose();
    super.dispose();
  }

  Future<void> _processPayment() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (_selectedSupplier == null ||
        _amountController.text.isEmpty ||
        user == null) {
      return;
    }

    final l10n = AppLocalizations.of(context)!;
    final amountText = _amountController.text.trim().replaceAll(' ', '').replaceAll(',', '.');
    final discountText = _discountController.text.trim().replaceAll(' ', '').replaceAll(',', '.');
    final amount = amountText.isEmpty ? 0.0 : (double.tryParse(amountText) ?? -1.0);
    final discount = discountText.isEmpty ? 0.0 : (double.tryParse(discountText) ?? -1.0);

    if (amount < 0 || discount < 0 || (amount <= 0 && discount <= 0)) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.invalidAmount)));
      }
      return;
    }

    if (_selectedPaymentMethod == 'cash' && amount > _cashBalance) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.insufficientFunds)));
      }
      return;
    }

    if (mounted) setState(() => _isProcessing = true);

    try {
      // 1. Snapshot current debt (Postgres triggers atomically update supplier debt, FIFO allocation, & cashbox)
      final debtBefore = _currentDebt;
      final totalReduction = ((amount + discount) * 100).roundToDouble() / 100;
      final debtAfter = ((debtBefore - totalReduction) * 100).roundToDouble() / 100;
      final transactionId = await TransactionService().recordTransaction(
        type: 'supplier_payment',
        partyId: _selectedSupplier!.id,
        partyType: 'supplier',
        amount: totalReduction,
        amountPaid: amount,
        debtBefore: debtBefore,
        debtAfter: debtAfter,
        sellerId: user.id,
        items: [],
        discount: discount,
        notes: 'Supplier Payment',
        paymentMethod: _selectedPaymentMethod,
      );

      if (transactionId == null) {
        throw Exception('Transaction creation failed');
      }

      // 2. Generate Receipt
      final displayId = transactionId.substring(0, 8).toUpperCase();

      final pdfFile = await ReceiptService.generateReceipt(
        orderId: displayId,
        profile: _selectedSupplier!.toJson(),
        items: [],
        totalAmount: 0,
        paidAmount: amount,
        previousDebt: debtBefore,
        discount: discount,
        paymentMethod: _getLocalizedPaymentMethod(_selectedPaymentMethod),
        isDebtPaymentOnly: true,
        isSupplierReceipt: true,
      );

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.paymentRecordedSharing)));
      }

      // 5. Share PDF (MUST AWAIT)
      final xFile = XFile(pdfFile.path);
      await Share.shareXFiles([
        xFile,
      ], text: 'Reçu de Paiement Fournisseur #$displayId');

      debugPrint('✅ Share completed');

      // 6. Update WhatsApp Status (robustly handles online/offline)
      await TransactionService().updateWhatsAppStatus(transactionId);

      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Error processing supplier payment: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erreur: $e')));
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  String _getLocalizedPaymentMethod(String value) {
    final l10n = AppLocalizations.of(context)!;
    switch (value) {
      case 'cash':
        return l10n.cash;
      case 'bank_transfer':
        return l10n.bankTransfer;
      case 'check':
        return l10n.check;
      case 'other':
        return l10n.other;
      default:
        return value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final amount = double.tryParse(_amountController.text) ?? 0;
    final isOverbalance = amount > _cashBalance;
    final isOverdebt = amount > _currentDebt;

    return AlertDialog(
      title: Text(l10n.paySupplier),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.searchForSupplier),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  return Autocomplete<Supplier>(
                    optionsBuilder: (TextEditingValue textEditingValue) {
                      if (textEditingValue.text.isEmpty) {
                        return const Iterable<Supplier>.empty();
                      }
                      return _supplierService.searchSuppliers(
                        textEditingValue.text,
                      );
                    },
                    displayStringForOption: (Supplier option) => option.name,
                    onSelected: (Supplier selection) {
                      setState(() {
                        _selectedSupplier = selection;
                        _currentDebt = 0;
                      });
                      _fetchDebt(selection.id);
                    },
                    fieldViewBuilder:
                        (context, controller, focusNode, onEditingComplete) {
                          return TextField(
                            controller: controller,
                            focusNode: focusNode,
                            decoration: InputDecoration(
                              labelText: l10n.name,
                              prefixIcon: const Icon(Icons.search),
                              border: const OutlineInputBorder(),
                            ),
                            onEditingComplete: onEditingComplete,
                          );
                        },
                    optionsViewBuilder: (context, onSelected, options) {
                      return Align(
                        alignment: Alignment.topLeft,
                        child: Material(
                          elevation: 4,
                          child: Container(
                            width: constraints.maxWidth,
                            constraints: const BoxConstraints(maxHeight: 200),
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: options.map((Supplier option) {
                                  return ListTile(
                                    title: Text(option.name),
                                    subtitle: Text(option.phone ?? ''),
                                    onTap: () => onSelected(option),
                                  );
                                }).toList(),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
              if (_selectedSupplier != null) ...[
                const SizedBox(height: 20),
                Text(
                  l10n.supplierNameLabel(_selectedSupplier!.name),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if (_isLoadingDebt)
                  const Padding(
                    padding: EdgeInsets.only(top: 12.0),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else ...[
                  const SizedBox(height: 10),
                  Text(
                    l10n.currentSupplierDebt(formatCurrency(_currentDebt)),
                    style: const TextStyle(
                      fontSize: 16,
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.soldeCaisse(formatCurrency(_cashBalance)),
                    style: TextStyle(
                      fontSize: 14,
                      color: _cashBalance > 0 ? Colors.green : Colors.red,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _amountController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: '${l10n.amount} (${l10n.currency})',
                            border: const OutlineInputBorder(),
                            errorText: isOverbalance
                                ? l10n.insufficientCashbox
                                : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 16,
                            ),
                          ),
                          onChanged: (value) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: _discountController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: l10n.discount,
                            border: const OutlineInputBorder(),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 16,
                            ),
                          ),
                          onChanged: (value) => setState(() {}),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: _selectedPaymentMethod,
                    decoration: InputDecoration(
                      labelText: l10n.paymentMethod,
                      border: const OutlineInputBorder(),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 16,
                      ),
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'cash',
                        child: Text(l10n.cash),
                      ),
                      DropdownMenuItem(
                        value: 'bank_transfer',
                        child: Text(l10n.bankTransfer),
                      ),
                      DropdownMenuItem(
                        value: 'check',
                        child: Text(l10n.check),
                      ),
                      DropdownMenuItem(
                        value: 'other',
                        child: Text(l10n.other),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _selectedPaymentMethod = value);
                      }
                    },
                  ),
                  if (isOverdebt && amount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8.0),
                      child: Text(
                        l10n.supplierCreditWarning(
                          formatCurrency(amount - _currentDebt),
                        ),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.no),
        ),
        ElevatedButton(
          onPressed:
              (_selectedSupplier != null &&
                  !_isProcessing &&
                  (_amountController.text.isNotEmpty ||
                      _discountController.text.isNotEmpty) &&
                  !isOverbalance)
              ? _processPayment
              : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red.shade700,
            foregroundColor: Colors.white,
          ),
          child: _isProcessing
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(l10n.confirmAndPrint),
        ),
      ],
    );
  }
}
