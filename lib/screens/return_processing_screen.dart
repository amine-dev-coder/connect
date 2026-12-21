import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:open_filex/open_filex.dart';
import '../utils/formatters.dart';
import '../services/transaction_service.dart';
import '../services/cash_register_service.dart';
import '../services/driver_permission_service.dart';
import '../services/receipt_service.dart';
import '../widgets/offline_banner.dart';

class ReturnProcessingScreen extends StatefulWidget {
  final Map<String, dynamic> transaction;
  final List<Map<String, dynamic>> items;
  final bool isSaleReturn; // true for sale_return, false for purchase_return

  const ReturnProcessingScreen({
    super.key,
    required this.transaction,
    required this.items,
    required this.isSaleReturn,
  });

  @override
  State<ReturnProcessingScreen> createState() => _ReturnProcessingScreenState();
}

class _ReturnItemState {
  final String id;
  final String name;
  final String? brand;
  final String? reference;
  final double originalQty;
  final double alreadyReturnedQty;
  final double originalPrice;
  
  double returnQty = 0;
  double overridePrice = 0;
  late TextEditingController priceController;

  _ReturnItemState({
    required this.id,
    required this.name,
    this.brand,
    this.reference,
    required this.originalQty,
    required this.alreadyReturnedQty,
    required this.originalPrice,
  }) {
    overridePrice = originalPrice;
    priceController = TextEditingController(text: originalPrice.toStringAsFixed(2));
  }

  void dispose() {
    priceController.dispose();
  }

  double get maxReturnable => originalQty - alreadyReturnedQty;
  double get totalReturn => returnQty * overridePrice;
}

class _ReturnProcessingScreenState extends State<ReturnProcessingScreen> {
  late List<_ReturnItemState> _returnItems;
  final TextEditingController _notesController = TextEditingController();
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    final headerDiscount = (widget.transaction['discount'] as num?)?.toDouble() ?? 0.0;
    final sumLines = widget.items.fold<double>(0.0, (acc, item) {
      final q = (item['quantity'] as num?)?.toDouble() ?? 0.0;
      final up = (item['unit_price'] as num?)?.toDouble() ?? 0.0;
      final tp = (item['total_price'] as num?)?.toDouble();
      return acc + (tp ?? (q * up));
    });
    final headerRatio = (headerDiscount > 0 && sumLines > 0)
        ? ((sumLines - headerDiscount) / sumLines).clamp(0.0, 1.0)
        : 1.0;

    _returnItems = widget.items.map((item) {
      final origQty = (item['quantity'] as num?)?.toDouble() ?? 0.0;
      final lineTp = (item['total_price'] as num?)?.toDouble();
      final discPct = (item['discount_percent'] as num?)?.toDouble() ?? 0.0;
      final unitRaw = (item['unit_price'] as num?)?.toDouble() ?? 0.0;
      final baseLineUnit = (lineTp != null && lineTp > 0 && origQty > 0)
          ? (lineTp / origQty)
          : (unitRaw * (1.0 - discPct / 100.0));
      final netUnitPrice = ((baseLineUnit * headerRatio) * 100).roundToDouble() / 100;

      return _ReturnItemState(
        id: item['id'].toString(),
        name: item['product_name'] ?? 'Unknown',
        brand: item['product_brand'],
        reference: item['product_reference'],
        originalQty: origQty,
        alreadyReturnedQty: (item['returned_quantity'] as num?)?.toDouble() ?? 0.0,
        originalPrice: netUnitPrice,
      );
    }).toList();
  }

  @override
  void dispose() {
    _notesController.dispose();
    for (var item in _returnItems) {
      item.dispose();
    }
    super.dispose();
  }

  double get _totalReturnValue {
    return _returnItems.fold(0.0, (sum, item) => sum + item.totalReturn);
  }


  void _showSettlementDialog() async {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Mode de règlement'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Montant total à retourner: ${formatCurrency(_totalReturnValue)}'),
              const SizedBox(height: 20),
              ListTile(
                leading: const Icon(Icons.account_balance_wallet),
                title: Text(widget.isSaleReturn ? 'Remboursement Espèces' : 'Encaissement Espèces'),
                onTap: () {
                  Navigator.pop(context);
                  _processReturn(applyToDebt: false);
                },
              ),
              ListTile(
                leading: const Icon(Icons.money_off),
                title: Text(widget.isSaleReturn ? 'Déduire de la dette Client' : 'Déduire de la dette Fournisseur'),
                onTap: () {
                  Navigator.pop(context);
                  _processReturn(applyToDebt: true);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _processReturn({required bool applyToDebt}) async {
    setState(() => _isProcessing = true);

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) throw Exception('Non authentifié');

      String? activeRegisterId;
      if (!applyToDebt) {
        final activeRegister = await CashRegisterService().getActiveRegister();
        if (activeRegister == null || activeRegister.isClosed) {
          throw Exception('Veuillez ouvrir une caisse pour un règlement en espèces.');
        }
        if (widget.isSaleReturn && activeRegister.expectedBalance < _totalReturnValue) {
          throw Exception(
            'Solde caisse insuffisant (${formatCurrency(activeRegister.expectedBalance)}) pour rembourser ${formatCurrency(_totalReturnValue)}.',
          );
        }
        activeRegisterId = activeRegister.id;
      }

      final returnRequests = _returnItems
          .where((i) => i.returnQty > 0)
          .map((i) => ReturnItemRequest(
                originalItemId: i.id,
                productName: i.name,
                productBrand: i.brand,
                productReference: i.reference,
                returnQty: i.returnQty,
                unitPrice: i.overridePrice,
              ))
          .toList();

      final parentTxId = widget.transaction['id'].toString();
      final category = widget.isSaleReturn ? 'sale_return' : 'purchase_return';
      
      // Determine partyType from transaction or default
      String partyType = widget.transaction['party_type'] ?? (widget.isSaleReturn ? 'customer' : 'supplier');

      final newReturnTxId = await TransactionService().processReturn(
        parentTransactionId: parentTxId,
        category: category,
        partyId: widget.transaction['party_id'].toString(),
        partyType: partyType,
        driverId: user.id,
        registerId: activeRegisterId,
        items: returnRequests,
        applyToDebt: applyToDebt,
        notes: _notesController.text.trim(),
      );

      // Fetch the CURRENT debt after return processing
      double currentDebt = 0.0;
      if (widget.transaction['party_id'] != null) {
        final partyId = widget.transaction['party_id'].toString();
        try {
          final profile = await Supabase.instance.client.from('profiles').select('total_debt').eq('id', partyId).maybeSingle();
          currentDebt = (profile?['total_debt'] as num?)?.toDouble() ?? 0.0;
        } catch (_) {}
      }

      // Generate Receipt
      final pdfFile = await ReceiptService.generateReceipt(
        orderId: newReturnTxId,
        profile: {
          'name': widget.transaction['party_name'] ?? 'Client Inconnu',
          'phone': widget.transaction['party_phone'],
        },
        items: returnRequests.map((r) => {
          'product_name': r.productName,
          'brand': r.productBrand,
          'reference': r.productReference,
          'quantity': r.returnQty.toInt(),
          'total_price': r.returnQty * r.unitPrice,
        }).toList(),
        totalAmount: _totalReturnValue,
        previousDebt: currentDebt,
        exactDebtAfter: currentDebt,
        isSupplierReceipt: !widget.isSaleReturn,
        isReturnReceipt: true,
        parentTransactionId: parentTxId,
      );

      if (mounted) {
        setState(() => _isProcessing = false);
        Navigator.pop(context, true); // Pop with success flag
        await OpenFilex.open(pdfFile.path);
      }

    } catch (e) {
      if (mounted) {
        setState(() => _isProcessing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur: ${e.toString()}')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final perms = DriverPermissionService();
    final requiredPerm = widget.isSaleReturn
        ? DriverPermissionKeys.returnsClientAvoir
        : DriverPermissionKeys.returnsSupplierAvoir;
    if (!perms.hasPermission(requiredPerm)) {
      return Scaffold(
        appBar: AppBar(
          title: Text(widget.isSaleReturn ? 'Retour Vente' : 'Retour Achat'),
        ),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Accès refusé : création d\'avoir non autorisée.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isSaleReturn ? 'Retour Vente' : 'Retour Achat'),
      ),
      body: Column(
        children: [
          const OfflineBanner(isAdmin: false),
          Expanded(
            child: _isProcessing
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      Expanded(
                  child: ListView.builder(
                    itemCount: _returnItems.length,
                    itemBuilder: (context, index) {
                      final item = _returnItems[index];
                      if (item.maxReturnable <= 0) return const SizedBox.shrink();

                      return Card(
                        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        child: Padding(
                          padding: const EdgeInsets.all(12.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(item.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  SizedBox(
                                    width: 120,
                                    child: TextField(
                                      controller: item.priceController,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      decoration: InputDecoration(
                                        labelText: widget.isSaleReturn ? 'Prix de retour' : 'Montant remboursé',
                                        isDense: true,
                                        border: const OutlineInputBorder(),
                                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                      ),
                                      onChanged: (val) {
                                        final parsed = double.tryParse(val.replaceAll(',', '.'));
                                        if (parsed == null) return;
                                        final clamped = parsed.clamp(0.0, item.originalPrice).toDouble();
                                        setState(() {
                                          item.overridePrice = clamped;
                                        });
                                      },
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.remove_circle_outline),
                                        onPressed: item.returnQty > 0
                                            ? () {
                                                setState(() => item.returnQty--);
                                              }
                                            : null,
                                      ),
                                      Text('${item.returnQty.toInt()}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                      IconButton(
                                        icon: const Icon(Icons.add_circle_outline),
                                        onPressed: item.returnQty < item.maxReturnable
                                            ? () {
                                                setState(() => item.returnQty++);
                                              }
                                            : null,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              Text(
                                'Max retournable: ${item.maxReturnable.toInt()} • Prix net max: ${formatCurrency(item.originalPrice)}',
                                style: const TextStyle(color: Colors.grey, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: TextField(
                    controller: _notesController,
                    decoration: const InputDecoration(
                      labelText: 'Motif / Observation (optionnel)',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    border: Border(
                      top: BorderSide(
                        color: Theme.of(context)
                            .colorScheme
                            .outlineVariant
                            .withValues(alpha: 0.4),
                      ),
                    ),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, -5))
                    ],
                  ),
                  child: SafeArea(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('Total Retour', style: TextStyle(color: Colors.grey)),
                            Text(
                              formatCurrency(_totalReturnValue),
                              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.red),
                            ),
                          ],
                        ),
                        ElevatedButton(
                          onPressed: _totalReturnValue > 0 ? _showSettlementDialog : null,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
                          ),
                          child: const Text('Traiter le retour'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

