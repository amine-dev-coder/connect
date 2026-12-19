import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../l10n/app_localizations.dart';
import '../models/profile.dart';
import '../services/customer_service.dart';
import '../services/order_service.dart';
import '../services/receipt_service.dart';
import '../services/transaction_service.dart';
import '../utils/formatters.dart';

class PayDebtDialog extends StatefulWidget {
  const PayDebtDialog({super.key});

  @override
  State<PayDebtDialog> createState() => _PayDebtDialogState();
}

class _PayDebtDialogState extends State<PayDebtDialog> {
  Profile? _selectedCustomer;
  double _currentDebt = 0;
  bool _isLoadingDebt = false;
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _discountController = TextEditingController();
  bool _isProcessing = false;
  String _selectedPaymentMethod = 'cash';

  final _orderService = OrderService();

  Future<void> _fetchDebt(String customerId) async {
    if (!mounted) return;
    setState(() => _isLoadingDebt = true);
    try {
      // Direct bind to profiles.total_debt
      final debt = await _orderService.getDebt(customerId);
      if (mounted) {
        setState(() {
          _currentDebt = debt;
          _isLoadingDebt = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching debt: $e');
      if (mounted) {
        setState(() => _isLoadingDebt = false);
      }
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _discountController.dispose();
    super.dispose();
  }

  Future<void> _processPayment() async {
    if (_selectedCustomer == null ||
        (_amountController.text.isEmpty && _discountController.text.isEmpty)) {
      return;
    }

    final amountText = _amountController.text.trim().replaceAll(' ', '').replaceAll(',', '.');
    final discountText = _discountController.text.trim().replaceAll(' ', '').replaceAll(',', '.');
    final amount = amountText.isEmpty ? 0.0 : (double.tryParse(amountText) ?? -1.0);
    final discount = discountText.isEmpty ? 0.0 : (double.tryParse(discountText) ?? -1.0);

    if (amount < 0 || discount < 0 || (amount <= 0 && discount <= 0)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context)!.invalidAmount)),
        );
      }
      return;
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    setState(() => _isProcessing = true);

    try {
      final totalReduction = ((amount + discount) * 100).roundToDouble() / 100;
      final debtAfter =
          ((_currentDebt - totalReduction) * 100).roundToDouble() / 100;

      // Record Transaction (Postgres triggers atomically update debt, FIFO invoice allocation, & cashbox)
      final transactionId = await TransactionService().recordTransaction(
        type: 'customer_payment',
        partyId: _selectedCustomer!.id,
        partyType: 'customer',
        amount: totalReduction,
        amountPaid: amount,
        debtBefore: _currentDebt,
        debtAfter: debtAfter,
        sellerId: user.id,
        items: [],
        discount: discount,
        notes: 'Debt Payment',
        paymentMethod: _selectedPaymentMethod,
      );

      if (transactionId == null) {
        throw Exception('Transaction creation failed');
      }

      // Generate Receipt
      final displayId = transactionId.substring(0, 8).toUpperCase();
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: displayId,
        profile: _selectedCustomer!.toJson(),
        items: [],
        totalAmount: 0,
        paidAmount: amount,
        previousDebt: _currentDebt,
        discount: discount,
        paymentMethod: _getLocalizedPaymentMethod(_selectedPaymentMethod),
        isDebtPaymentOnly: true,
      );

      if (mounted) {
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.paymentRecordedSharing)));
      }

      // Share (MUST AWAIT)
      final xFile = XFile(pdfFile.path);
      await Share.shareXFiles([
        xFile,
      ], text: 'Receipt for Debt Payment #$displayId');

      debugPrint('✅ Share completed');

      // Update WhatsApp status (robustly handles online/offline)
      await TransactionService().updateWhatsAppStatus(transactionId);

      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Error processing debt payment: $e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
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
    return AlertDialog(
      title: Text(l10n.payDebtOnly),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_selectedCustomer == null) Text(l10n.searchCustomerDebt),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  return Autocomplete<Profile>(
                    optionsBuilder: (TextEditingValue textEditingValue) {
                      if (textEditingValue.text.isEmpty) {
                        return const Iterable<Profile>.empty();
                      }
                      return CustomerService().searchCustomers(
                        textEditingValue.text,
                      );
                    },
                    displayStringForOption: (Profile option) => option.name,
                    onSelected: (Profile selection) {
                      setState(() {
                        _selectedCustomer = selection;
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
                                children: options.map((Profile option) {
                                  return Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ListTile(
                                        dense: true,
                                        visualDensity: VisualDensity.compact,
                                        leading: const CircleAvatar(
                                          radius: 16,
                                          backgroundColor: Colors.blue,
                                          child: Icon(
                                            Icons.person,
                                            size: 16,
                                            color: Colors.white,
                                          ),
                                        ),
                                        title: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Expanded(
                                              child: Text(
                                                option.name,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 14,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              formatCurrency(option.totalDebt),
                                              style: const TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w900,
                                                color: Colors.redAccent,
                                              ),
                                            ),
                                          ],
                                        ),
                                        subtitle: Row(
                                          children: [
                                            const Icon(
                                              Icons.phone,
                                              size: 12,
                                              color: Colors.grey,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              option.phone ?? '---',
                                              style: const TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey,
                                              ),
                                            ),
                                          ],
                                        ),
                                        onTap: () => onSelected(option),
                                      ),
                                      const Divider(height: 1),
                                    ],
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

              if (_selectedCustomer != null) ...[
                const SizedBox(height: 20),
                Text(
                  l10n.customerName(_selectedCustomer!.name),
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
                    l10n.currentDebt(formatCurrency(_currentDebt)),
                    style: const TextStyle(
                      fontSize: 16,
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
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
                            labelText: l10n.amountReceived(l10n.currency),
                            border: const OutlineInputBorder(),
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
                      DropdownMenuItem(value: 'cash', child: Text(l10n.cash)),
                      DropdownMenuItem(
                        value: 'bank_transfer',
                        child: Text(l10n.bankTransfer),
                      ),
                      DropdownMenuItem(value: 'check', child: Text(l10n.check)),
                      DropdownMenuItem(value: 'other', child: Text(l10n.other)),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _selectedPaymentMethod = value);
                      }
                    },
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
              (_selectedCustomer != null &&
                  !_isProcessing &&
                  (_amountController.text.isNotEmpty ||
                      _discountController.text.isNotEmpty))
              ? _processPayment
              : null,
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
