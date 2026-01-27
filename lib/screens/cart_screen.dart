import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import '../providers/cart_provider.dart';
import '../utils/formatters.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../services/receipt_service.dart';
import '../services/profile_service.dart';
import '../services/order_service.dart' as import_order_service;
import '../models/profile.dart';
import '../widgets/payment_confirmation_dialog.dart';
import '../models/enums.dart';
import '../services/cash_register_service.dart';

class CartScreen extends StatefulWidget {
  final bool isDriverSale;

  const CartScreen({super.key, this.isDriverSale = false});

  @override
  State<CartScreen> createState() => _CartScreenState();
}

class _CartScreenState extends State<CartScreen> {
  bool _isLoading = false;
  final _amountController = TextEditingController();

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<String> _fetchWhatsAppNumber() async {
    try {
      final data = await Supabase.instance.client
          .from('settings')
          .select('value')
          .eq('key', 'whatsapp_number')
          .single();

      if (data == null) {
        return '213668272043';
      }

      final record = data as Map<String, dynamic>;
      return record['value']?.toString() ?? '213668272043';
    } catch (e) {
      print('Error fetching whatsapp: $e');
      return '213668272043';
    }
  }

  Future<void> _processOrderAndShare() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    setState(() => _isLoading = true);
    try {
      final cart = Provider.of<CartProvider>(context, listen: false);

      // 1. Prepare items for database
      final List<Map<String, dynamic>> orderItems =
          cart.items.values.map((item) {
        return {
          'product_name': item.product.name,
          'quantity': item.quantity,
          'total_price': item.totalPrice,
        };
      }).toList();

      late Map<String, dynamic> profileData;
      String customerId;

      if (widget.isDriverSale) {
        final result = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (context) => PaymentConfirmationDialog(
            totalAmount: cart.totalAmount,
            isDirectSale: true,
          ),
        );

        if (result == null) {
          setState(() => _isLoading = false);
          return;
        }

        final paidAmount = result['paid'] ?? 0.0;
        final discount = result['discount'] ?? 0.0;
        final customerName = result['name'] ?? 'Walk-in Customer';
        final customerPhone = result['phone'] ?? '';
        final selectedCustomerId = result['customerId'];

        customerId = selectedCustomerId ?? user.id;
        profileData = {
          'name': customerName,
          'phone': customerPhone,
          'address': 'Direct Sale',
        };

        // 3. Create Order (Driver Specific)
        final previousDebt =
            await import_order_service.OrderService().getDebt(customerId);

        final Map<String, dynamic> val = {
          'customer_id': customerId,
          'total_amount': cart.totalAmount - discount,
          'status': 'delivered',
          'items': orderItems,
          'paid_amount': paidAmount,
          'driver_id': user.id,
          'delivered_by': user.id,
          'delivered_at': DateTime.now().toIso8601String(),
        };

        final insertedOrder = (await Supabase.instance.client
            .from('orders')
            .insert(val)
            .select('id')
            .single()) as Map<String, dynamic>;

        final orderIdRaw = insertedOrder['id']?.toString() ?? 'UNKNOWN';
        final orderId = orderIdRaw.length >= 8
            ? orderIdRaw.substring(0, 8).toUpperCase()
            : orderIdRaw.toUpperCase();

        final pdfFile = await ReceiptService.generateReceipt(
          orderId: orderId,
          profile: profileData,
          items: orderItems,
          totalAmount: cart.totalAmount,
          paidAmount: paidAmount,
          previousDebt: previousDebt,
          discount: discount,
        );

        // Add to Cash Register
        if (paidAmount > 0) {
          await CashRegisterService().addTransactionByDate(
            DateTime.now(),
            'Sale - $customerName',
            paidAmount,
            true,
            'sale',
          );
        }

        // Success path
        _finalizeOrder(orderId, profileData, pdfFile);
      } else {
        // Regular User Checkout
        final profile = (await Supabase.instance.client
            .from('profiles')
            .select('name, address, phone')
            .eq('id', user.id)
            .single()) as Map<String, dynamic>;
        profileData = profile;
        customerId = user.id;

        final previousDebt =
            await import_order_service.OrderService().getDebt(customerId);

        final Map<String, dynamic> val = {
          'customer_id': customerId,
          'total_amount': cart.totalAmount,
          'status': 'pending',
          'items': orderItems,
          'paid_amount': 0,
        };

        final insertedOrder = (await Supabase.instance.client
            .from('orders')
            .insert(val)
            .select('id')
            .single()) as Map<String, dynamic>;

        final orderIdRaw = insertedOrder['id']?.toString() ?? 'UNKNOWN';
        final orderId = orderIdRaw.length >= 8
            ? orderIdRaw.substring(0, 8).toUpperCase()
            : orderIdRaw.toUpperCase();

        final pdfFile = await ReceiptService.generateReceipt(
          orderId: orderId,
          profile: profileData,
          items: orderItems,
          totalAmount: cart.totalAmount,
          paidAmount: null,
          previousDebt: previousDebt,
          discount: 0.0,
        );

        final String driverNumber = await _fetchWhatsAppNumber();
        await Clipboard.setData(ClipboardData(text: driverNumber));

        _finalizeOrder(orderId, profileData, pdfFile);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _finalizeOrder(
      String orderId, Map<String, dynamic> profileData, File pdfFile) async {
    final cart = Provider.of<CartProvider>(context, listen: false);
    if (mounted) {
      final msg = widget.isDriverSale
          ? 'Sale Completed! Receipt Generated.'
          : 'Receipt Generated! Driver number copied.';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(seconds: 4),
          backgroundColor: Colors.blue,
        ),
      );
    }

    await Share.shareXFiles(
      [XFile(pdfFile.path)],
      text: 'Receipt #$orderId from ${profileData['name']}',
    );

    cart.clear();

    if (mounted) {
      if (widget.isDriverSale) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      } else {
        Navigator.of(context).pop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: BrandedAppBar(
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep),
            onPressed: () {
              showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(AppLocalizations.of(context)!.clearCart),
                  content: Text(AppLocalizations.of(context)!.clearCartConfirm),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(AppLocalizations.of(context)!.no),
                    ),
                    TextButton(
                      onPressed: () {
                        Provider.of<CartProvider>(context, listen: false)
                            .clear();
                        Navigator.of(ctx).pop();
                      },
                      child: Text(AppLocalizations.of(context)!.yes),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
      body: Consumer<CartProvider>(
        builder: (ctx, cart, child) {
          if (cart.itemCount == 0) {
            return Center(child: Text(AppLocalizations.of(context)!.cartEmpty));
          }
          return Column(
            children: [
              Expanded(
                child: ListView.builder(
                  itemCount: cart.items.length,
                  itemBuilder: (ctx, i) {
                    final item = cart.items.values.toList()[i];
                    final product = item.product;

                    final cartons = item.cartons;
                    final units = item.units;

                    return Dismissible(
                      key: ValueKey(product.id),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.error,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        alignment: Alignment.centerRight,
                        child: const Icon(Icons.delete_outline,
                            color: Colors.white, size: 32),
                      ),
                      onDismissed: (direction) {
                        cart.removeItem(product.id);
                      },
                      child: Card(
                        elevation: 0,
                        margin: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                          side: BorderSide(
                            color: Theme.of(context)
                                .colorScheme
                                .outlineVariant
                                .withOpacity(0.5),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12.0),
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .primary
                                    .withOpacity(0.1),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Icon(Icons.inventory_2_outlined,
                                  color: Theme.of(context).colorScheme.primary),
                            ),
                            title: Text(
                              product.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 4),
                                Text(
                                  AppLocalizations.of(context)!
                                      .cartonUnitFormat(cartons, units),
                                  style: TextStyle(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  formatCurrency(item.totalPrice),
                                  style: TextStyle(
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 15),
                                ),
                              ],
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .surfaceVariant
                                        .withOpacity(0.3),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        icon:
                                            const Icon(Icons.remove, size: 18),
                                        onPressed: () {
                                          cart.addItem(
                                              product, item.quantity - 1);
                                        },
                                      ),
                                      Text(
                                        '${item.quantity}',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 14),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(Icons.add, size: 18),
                                        onPressed: () {
                                          cart.addItem(
                                              product, item.quantity + 1);
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                IconButton(
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    color: Theme.of(context).colorScheme.error,
                                    size: 24,
                                  ),
                                  onPressed: () {
                                    cart.removeItem(product.id);
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(30)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 20,
                      offset: const Offset(0, -10),
                    ),
                  ],
                ),
                child: SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              AppLocalizations.of(context)!.total,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Text(
                            formatCurrency(cart.totalAmount),
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(
                        width: double
                            .infinity, // Fixed height issue by removing height: 60 and letting it wrap or be flexible
                        child: _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : ElevatedButton(
                                onPressed: _processOrderAndShare,
                                style: ElevatedButton.styleFrom(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 16),
                                  backgroundColor:
                                      Theme.of(context).colorScheme.primary,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                ),
                                child: Text(
                                  widget.isDriverSale
                                      ? AppLocalizations.of(context)!
                                          .completeSale
                                      : AppLocalizations.of(context)!
                                          .confirmOrder,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 1,
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
