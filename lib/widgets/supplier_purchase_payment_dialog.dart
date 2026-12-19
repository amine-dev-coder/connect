import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';

class SupplierPurchasePaymentDialog extends StatefulWidget {
  final double totalAmount;
  final String supplierName;
  final double supplierDebt;

  const SupplierPurchasePaymentDialog({
    super.key,
    required this.totalAmount,
    required this.supplierName,
    this.supplierDebt = 0.0,
  });

  @override
  State<SupplierPurchasePaymentDialog> createState() =>
      _SupplierPurchasePaymentDialogState();
}

class _SupplierPurchasePaymentDialogState
    extends State<SupplierPurchasePaymentDialog> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _discountController = TextEditingController();

  double _discount = 0;
  double _paid = 0;

  @override
  void initState() {
    super.initState();
    _paid = widget.totalAmount + widget.supplierDebt;
    _amountController.text = _paid.toStringAsFixed(0);
  }

  @override
  void dispose() {
    _amountController.dispose();
    _discountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final double netPayable = widget.totalAmount + widget.supplierDebt - _discount;

    return AlertDialog(
      title: Text(l10n.confirmPurchase),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Summary Info
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.green.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.store, color: Colors.green),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.supplierName,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.green,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Total
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.total,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    formatCurrency(widget.totalAmount),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.green,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Dette actuelle',
                    style: TextStyle(
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    formatCurrency(widget.supplierDebt),
                    style: TextStyle(
                      fontSize: 18,
                      color: widget.supplierDebt > 0 ? Colors.red : Colors.grey,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Discount
              TextField(
                controller: _discountController,
                decoration: InputDecoration(
                  labelText: l10n.discountAmount,
                  prefixIcon: const Icon(Icons.discount_outlined),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                keyboardType: TextInputType.number,
                onChanged: (value) {
                  setState(() {
                    final parsed = double.tryParse(value) ?? 0;
                    _discount = parsed.clamp(0.0, widget.totalAmount);
                  });
                },
              ),
              const SizedBox(height: 12),

              // Net to Pay
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.netToPay,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    formatCurrency(netPayable),
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.green,
                      fontSize: 18,
                    ),
                  ),
                ],
              ),
              const Divider(height: 32),

              // Paid Amount
              TextField(
                controller: _amountController,
                decoration: InputDecoration(
                  labelText: l10n.amountPaid,
                  prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                  border: const OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
                onChanged: (value) {
                  setState(() {
                    _paid = double.tryParse(value) ?? 0;
                  });
                },
              ),

              // Cash Deduction Warning
              if (_paid > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline,
                        size: 16,
                        color: Colors.orange,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          l10n.cashRegisterDeductionWarning(
                            formatCurrency(_paid),
                          ),
                          style: TextStyle(
                            color: Colors.grey.shade700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 24),

              // Actions
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: () {
                    final clampedDiscount = _discount.clamp(0.0, widget.totalAmount);
                    final cleanPaid = _paid < 0 ? 0.0 : _paid;
                    Navigator.pop(context, {
                      'paid': cleanPaid,
                      'discount': clampedDiscount,
                    });
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    l10n.confirmPurchase,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
