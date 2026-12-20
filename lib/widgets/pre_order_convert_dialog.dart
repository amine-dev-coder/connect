import 'package:flutter/material.dart';
import '../models/pre_order.dart';
import '../models/pre_order_item.dart';
import '../models/product.dart';
import '../services/pre_order_service.dart';
import '../utils/formatters.dart';

class PreOrderConvertDialog extends StatefulWidget {
  final PreOrder preOrder;
  final List<PreOrderItem> items;
  final Map<String, Product> catalogProducts;
  final String partyName;
  final double currentDebt;

  const PreOrderConvertDialog({
    super.key,
    required this.preOrder,
    required this.items,
    required this.catalogProducts,
    required this.partyName,
    this.currentDebt = 0.0,
  });

  @override
  State<PreOrderConvertDialog> createState() => _PreOrderConvertDialogState();
}

class _PreOrderConvertDialogState extends State<PreOrderConvertDialog> {
  final _amountController = TextEditingController(text: '0');
  final _notesController = TextEditingController();

  String _paymentMethod = 'Espèces';
  String? _registerId;
  double? _registerBalance;
  bool _hasOpenRegister = false;
  bool _loadingRegister = true;
  bool _allowRefusedOrCancelled = false;
  double _paidAmount = 0.0;

  bool get _isDevis => widget.preOrder.type == 'devis';
  bool get _isRefusedOrCancelled =>
      widget.preOrder.status == 'Refusé' || widget.preOrder.status == 'Annulé';

  double get _subtotal =>
      widget.items.fold<double>(0.0, (sum, i) => sum + i.totalPrice);
  double get _netTotal {
    final n = _subtotal - widget.preOrder.discount;
    return n < 0 ? 0.0 : ((n * 100).roundToDouble() / 100.0);
  }

  List<String> get _stockWarnings {
    if (!_isDevis) return const [];
    final warnings = <String>[];
    for (final item in widget.items) {
      final prod = item.productId != null ? widget.catalogProducts[item.productId!] : null;
      final stock = prod?.stockActuel ?? 0;
      if (prod != null && item.quantity > stock) {
        warnings.add(
          '${item.name}: qté ${item.quantity.toInt()} > stock ($stock)',
        );
      }
    }
    return warnings;
  }

  @override
  void initState() {
    super.initState();
    _loadDriverRegister();
  }

  Future<void> _loadDriverRegister() async {
    final reg = await PreOrderService().getOpenDriverRegister();
    if (mounted) {
      setState(() {
        _loadingRegister = false;
        if (reg != null) {
          _hasOpenRegister = true;
          _registerId = reg['id']?.toString();
          _registerBalance = (reg['current_balance'] as num?)?.toDouble() ?? 0.0;
        }
      });
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  void _setPaid(double val) {
    final maxAllowed = widget.currentDebt + _netTotal;
    final clean = val.clamp(0.0, maxAllowed < _netTotal ? _netTotal : maxAllowed);
    setState(() {
      _paidAmount = ((clean * 100).roundToDouble() / 100.0);
      _amountController.text = _paidAmount == 0
          ? '0'
          : _paidAmount.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
    });
  }

  @override
  Widget build(BuildContext context) {
    final warnings = _stockWarnings;
    final bool needsCashboxBlock = _paidAmount > 0 &&
        _paymentMethod == 'Espèces' &&
        !_hasOpenRegister;
    final bool insufficientSupplierCash = !_isDevis &&
        _paidAmount > 0 &&
        _paymentMethod == 'Espèces' &&
        _hasOpenRegister &&
        (_registerBalance ?? 0.0) < _paidAmount;

    return AlertDialog(
      title: Text(
        _isDevis
            ? 'Convertir ${widget.preOrder.docRef} en Vente'
            : 'Convertir ${widget.preOrder.docRef} en Achat',
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Summary card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_isDevis ? "Client" : "Fournisseur"} : ${widget.partyName}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text('Dette actuelle : ${formatCurrency(widget.currentDebt)}',
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                    const Divider(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Sous-total :'),
                        Text(formatCurrency(_subtotal)),
                      ],
                    ),
                    if (widget.preOrder.discount > 0) ...[
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Remise globale :'),
                          Text('- ${formatCurrency(widget.preOrder.discount)}',
                              style: const TextStyle(color: Colors.red)),
                        ],
                      ),
                    ],
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Total Net :', style: TextStyle(fontWeight: FontWeight.bold)),
                        Text(
                          formatCurrency(_netTotal),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              if (warnings.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.orange.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '⚠️ Stock insuffisant (déficit FIFO possible) :',
                        style: TextStyle(fontWeight: FontWeight.bold, color: Colors.deepOrange, fontSize: 12),
                      ),
                      const SizedBox(height: 4),
                      ...warnings.take(4).map((w) => Text('• $w', style: const TextStyle(fontSize: 11.5))),
                    ],
                  ),
                ),
              ],

              if (_isRefusedOrCancelled) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.red.withValues(alpha: 0.35),
                    ),
                  ),
                  child: CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: _allowRefusedOrCancelled,
                    onChanged: (v) => setState(() => _allowRefusedOrCancelled = v ?? false),
                    title: Text(
                      'Confirmer la conversion malgré le statut "${widget.preOrder.status}"',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.red),
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 12),

              // Quick pay buttons
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _setPaid(0.0),
                      child: const Text('0 DA (Crédit)', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _setPaid(_netTotal),
                      child: const Text('Payer 100%', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              TextField(
                controller: _amountController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: _isDevis ? 'Montant encaissé (DA)' : 'Montant réglé au fournisseur (DA)',
                  prefixIcon: const Icon(Icons.payments_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
                onChanged: (v) {
                  final parsed = double.tryParse(v.replaceAll(',', '.')) ?? 0.0;
                  setState(() => _paidAmount = parsed < 0 ? 0.0 : parsed);
                },
              ),
              const SizedBox(height: 10),

              DropdownButtonFormField<String>(
                initialValue: _paymentMethod,
                decoration: InputDecoration(
                  labelText: 'Mode de paiement',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
                items: const ['Espèces', 'Chèque', 'Virement']
                    .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _paymentMethod = val);
                },
              ),
              const SizedBox(height: 8),

              if (!_loadingRegister)
                Text(
                  _hasOpenRegister
                      ? 'Caisse livreur ouverte : ${formatCurrency(_registerBalance ?? 0.0)}'
                      : 'Aucune caisse livreur ouverte (règlement 0 DA / Crédit uniquement)',
                  style: TextStyle(
                    fontSize: 12,
                    color: _hasOpenRegister ? Colors.green.shade700 : Colors.orange.shade800,
                    fontWeight: FontWeight.w600,
                  ),
                ),

              if (needsCashboxBlock)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Ouvrez votre caisse pour encaisser/décaisser en espèces, ou choisissez 0 DA (Crédit).',
                    style: TextStyle(color: Colors.red, fontSize: 11.5),
                  ),
                ),
              if (insufficientSupplierCash)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Solde caisse insuffisant (${formatCurrency(_registerBalance ?? 0.0)}).',
                    style: const TextStyle(color: Colors.red, fontSize: 11.5),
                  ),
                ),

              const SizedBox(height: 10),
              TextField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Notes de conversion (optionnel)',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('Annuler'),
        ),
        ElevatedButton(
          onPressed: (needsCashboxBlock ||
                  insufficientSupplierCash ||
                  (_isRefusedOrCancelled && !_allowRefusedOrCancelled))
              ? null
              : () {
                  Navigator.of(context).pop({
                    'amountPaid': _paidAmount,
                    'paymentMethod': _paymentMethod,
                    'registerId': _registerId,
                    'notes': _notesController.text.trim(),
                    'allowRefusedOrCancelled': _allowRefusedOrCancelled,
                  });
                },
          child: const Text('Confirmer la Conversion'),
        ),
      ],
    );
  }
}
