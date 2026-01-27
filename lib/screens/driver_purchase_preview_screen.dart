import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../models/supplier.dart';
import '../models/purchase.dart';
import '../models/product.dart'; // Needed if we reload product picker or similar
import '../services/supplier_service.dart';
import '../utils/formatters.dart';

class DriverPurchasePreviewScreen extends StatefulWidget {
  final Supplier supplier;
  final List<PurchaseItem> initialItems;
  final double initialTotal;

  const DriverPurchasePreviewScreen({
    super.key,
    required this.supplier,
    required this.initialItems,
    required this.initialTotal,
  });

  @override
  State<DriverPurchasePreviewScreen> createState() =>
      _DriverPurchasePreviewScreenState();
}

class _DriverPurchasePreviewScreenState
    extends State<DriverPurchasePreviewScreen> {
  late List<PurchaseItem> _items;
  late TextEditingController _paidAmountCtrl;
  final _supplierService = SupplierService();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    // clone items to allow editing without affecting previous screen state implies we need a way to deep copy or just copy list reference if they are immutable-ish models (recreated on edit)
    // Since PurchaseItem is immutable and we replace them on edit, copying the list is enough.
    _items = List.from(widget.initialItems);

    // Default paid amount is total amount
    _paidAmountCtrl =
        TextEditingController(text: widget.initialTotal.toStringAsFixed(0));
  }

  @override
  void dispose() {
    _paidAmountCtrl.dispose();
    super.dispose();
  }

  double get _currentTotal =>
      _items.fold(0, (sum, item) => sum + item.totalPrice);

  void _updateItem(int index, int quantity, double price) {
    if (quantity == 0) {
      // Logic decision: Removing item completely if 0? Or just keeping 0?
      // User said "add/remove products", so removing on 0 makes sense or separate delete button.
      // Let's keep it simple: 0 is 0. If they want to remove, maybe a delete icon?
      // Reusing logic from previous screen: quantity 0 is allowed but filtered on save.
    }

    final oldItem = _items[index];
    final newItem = PurchaseItem(
      purchaseId: '',
      productId: oldItem.productId,
      productName: oldItem.productName,
      quantity: quantity,
      unitPrice: price,
      totalPrice: quantity * price,
      lastPurchasePrice: oldItem.lastPurchasePrice,
    );

    setState(() {
      _items[index] = newItem;
      // Auto-update paid amount if it matched the total previously?
      // Logic: If user hasn't manually touched paid amount (hard to track), or simple heuristic:
      // If paid amount == old total, update to new total?
      // Let's explicitly keep it manual as requested "editable field".
      // But maybe convenient to set it to total if they match.
      // For safety, let's just let user edit it.
    });
  }

  Future<void> _confirmPurchase() async {
    final l10n = AppLocalizations.of(context)!;
    final validItems = _items.where((i) => i.quantity > 0).toList();
    if (validItems.isEmpty) return;

    final paidAmount = double.tryParse(_paidAmountCtrl.text) ?? 0.0;

    setState(() => _isLoading = true);

    try {
      await _supplierService.recordPurchase(
        supplierId: widget.supplier.id,
        supplierName: widget.supplier.name,
        totalAmount: _currentTotal,
        paidAmount: paidAmount,
        items: validItems,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(l10n.purchaseSaved), backgroundColor: Colors.green),
        );
        // Pop all the way back to dashboard
        Navigator.popUntil(context,
            (route) => route.settings.name == '/driver_home' || route.isFirst);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final paidAmount = double.tryParse(_paidAmountCtrl.text) ?? 0.0;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.previewReceipt)),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Header Info
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.grey.shade100,
                  child: Row(
                    children: [
                      const Icon(Icons.store, color: Colors.blue),
                      const SizedBox(width: 8),
                      Text(
                        widget.supplier.name,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),

                // Editable List
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      // Reuse similar row widget or redefine simplified one
                      // Need to allow edits.
                      return _PreviewItemRow(
                        item: _items[index],
                        onChanged: (q, p) => _updateItem(index, q, p),
                      );
                    },
                  ),
                ),

                // Bottom Summary & Pay
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black12,
                          blurRadius: 10,
                          offset: const Offset(0, -4))
                    ],
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  child: SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Totals
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(l10n.totalDue,
                                style: const TextStyle(fontSize: 16)),
                            Text(formatCurrency(_currentTotal),
                                style: const TextStyle(
                                    fontSize: 20, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 16),

                        // Paid Amount Field
                        TextField(
                          controller: _paidAmountCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: l10n.amountPaid,
                            border: const OutlineInputBorder(),
                            prefixIcon: const Icon(Icons.attach_money),
                            suffixText: 'DA',
                          ),
                          onChanged: (val) =>
                              setState(() {}), // Refresh UI for warning
                        ),

                        // Cash Deduction Warning
                        if (paidAmount > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 8.0),
                            child: Row(
                              children: [
                                const Icon(Icons.info_outline,
                                    size: 16, color: Colors.orange),
                                const SizedBox(width: 4),
                                Expanded(
                                    child: Text(
                                        l10n.cashRegisterDeductionWarning(
                                            formatCurrency(paidAmount)),
                                        style: TextStyle(
                                            color: Colors.grey.shade700,
                                            fontSize: 12))),
                              ],
                            ),
                          ),

                        const SizedBox(height: 20),

                        // Confirm Button
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: _items.any((i) => i.quantity > 0)
                                ? _confirmPurchase
                                : null,
                            icon: const Icon(Icons.check_circle),
                            label: Text(l10n.confirmAndPay),
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              backgroundColor: Colors.green,
                              foregroundColor: Colors.white,
                              textStyle: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _PreviewItemRow extends StatefulWidget {
  final PurchaseItem item;
  final Function(int, double) onChanged;

  const _PreviewItemRow({required this.item, required this.onChanged});

  @override
  State<_PreviewItemRow> createState() => _PreviewItemRowState();
}

class _PreviewItemRowState extends State<_PreviewItemRow> {
  late TextEditingController _qCtrl;
  late TextEditingController _pCtrl;

  @override
  void initState() {
    super.initState();
    _qCtrl = TextEditingController(text: widget.item.quantity.toString());
    _pCtrl =
        TextEditingController(text: widget.item.unitPrice.toStringAsFixed(0));
  }

  void _notify() {
    final q = int.tryParse(_qCtrl.text) ?? 0;
    final p = double.tryParse(_pCtrl.text) ?? 0.0;
    widget.onChanged(q, p);
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Text(widget.item.productName,
                  style: const TextStyle(fontWeight: FontWeight.w500)),
            ),
            Expanded(
              flex: 2,
              child: TextField(
                controller: _qCtrl,
                keyboardType: TextInputType.number,
                decoration:
                    const InputDecoration(labelText: 'Qty', isDense: true),
                onChanged: (_) => _notify(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextField(
                controller: _pCtrl,
                keyboardType: TextInputType.number,
                decoration:
                    const InputDecoration(labelText: 'Price', isDense: true),
                onChanged: (_) => _notify(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
