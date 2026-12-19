import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/cart_provider.dart';
import '../utils/formatters.dart';
import '../screens/cart_screen.dart';

class CartTotalBar extends StatelessWidget {
  final bool isDriverSale;
  final bool isPreOrder;
  final String? preOrderType;
  final String? existingPreOrderId;
  final DateTime? existingPreOrderValidUntil;
  final String? initialCustomerId;
  final String? initialCustomerName;
  final String? initialCustomerPhone;
  final double? existingPreOrderDiscount;
  final String? existingPreOrderNotes;
  final String? existingPreOrderStatus;

  const CartTotalBar({
    super.key, 
    this.isDriverSale = false,
    this.isPreOrder = false,
    this.preOrderType,
    this.existingPreOrderId,
    this.existingPreOrderValidUntil,
    this.initialCustomerId,
    this.initialCustomerName,
    this.initialCustomerPhone,
    this.existingPreOrderDiscount,
    this.existingPreOrderNotes,
    this.existingPreOrderStatus,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 20,
            offset: const Offset(0, -10),
          ),
        ],
      ),
      child: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppLocalizations.of(context)!.total,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Consumer<CartProvider>(
                    builder: (ctx, cart, _) => Text(
                      formatCurrency(cart.totalAmount),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (ctx) => CartScreen(
                      isDriverSale: isDriverSale,
                      isPreOrder: isPreOrder,
                      preOrderType: preOrderType,
                      existingPreOrderId: existingPreOrderId,
                      existingPreOrderValidUntil: existingPreOrderValidUntil,
                      initialCustomerId: initialCustomerId,
                      initialCustomerName: initialCustomerName,
                      initialCustomerPhone: initialCustomerPhone,
                      existingPreOrderDiscount: existingPreOrderDiscount,
                      existingPreOrderNotes: existingPreOrderNotes,
                      existingPreOrderStatus: existingPreOrderStatus,
                    ),
                  ),
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
              ),
              child: Row(
                children: [
                  const Icon(Icons.shopping_cart_outlined),
                  const SizedBox(width: 8),
                  Text(
                    AppLocalizations.of(context)!.cart,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
