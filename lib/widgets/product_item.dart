import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/product.dart';
import '../providers/cart_provider.dart';
import '../services/storage_service.dart';
import '../utils/constants.dart';
import '../utils/formatters.dart';

class StockStatusBadge extends StatelessWidget {
  final Product product;
  final bool? forceStaffView;

  const StockStatusBadge({
    super.key,
    required this.product,
    this.forceStaffView,
  });

  static String formatStockNumber(double stock) {
    if (stock == stock.roundToDouble()) {
      return stock.toInt().toString();
    }
    return stock.toStringAsFixed(1);
  }

  static bool isStaffUser() {
    final role = StorageService().getUserRole()?.toLowerCase();
    return role == AppConstants.roleAdmin || role == AppConstants.roleDriver;
  }

  @override
  Widget build(BuildContext context) {
    final bool isStaff = forceStaffView ?? isStaffUser();
    if (!isStaff) {
      return const SizedBox.shrink();
    }

    final l10n = AppLocalizations.of(context)!;
    final double stock = product.effectiveStock;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    final Color bg;
    final Color border;
    final Color fg;
    final IconData icon;

    if (product.isOutOfStock) {
      bg = isDark ? const Color(0xFF450A0A) : const Color(0xFFFEE2E2);
      border = isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFECACA);
      fg = isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C);
      icon = Icons.error_outline_rounded;
    } else if (product.isLowStock) {
      bg = isDark ? const Color(0xFF451A03) : const Color(0xFFFEF3C7);
      border = isDark ? const Color(0xFF78350F) : const Color(0xFFFDE68A);
      fg = isDark ? const Color(0xFFFCD34D) : const Color(0xFFB45309);
      icon = Icons.warning_amber_rounded;
    } else {
      bg = isDark ? const Color(0xFF052E16) : const Color(0xFFDCFCE7);
      border = isDark ? const Color(0xFF14532D) : const Color(0xFFBBF7D0);
      fg = isDark ? const Color(0xFF86EFAC) : const Color(0xFF166534);
      icon = Icons.check_circle_outline_rounded;
    }

    final qtyStr = formatStockNumber(stock);
    String label;
    if (product.isOutOfStock) {
      label = '${l10n.stockOutOfStock} ($qtyStr)';
    } else {
      final col = product.piecesPerCarton;
      if (col > 1 && stock >= col) {
        final cartons = stock.floor() ~/ col;
        label = '${l10n.stockAvailableCount(qtyStr)} ($cartons col)';
      } else {
        label = l10n.stockAvailableCount(qtyStr);
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

class ProductItem extends StatefulWidget {
  final Product product;

  const ProductItem({super.key, required this.product});

  @override
  State<ProductItem> createState() => _ProductItemState();
}

class _ProductItemState extends State<ProductItem> {
  static const _indigo600 = Color(0xFF4F46E5);
  static const _indigo400 = Color(0xFF818CF8);

  final _quantityController = TextEditingController();
  final _focusNode = FocusNode();
  int _lastSyncedCartQty = -1;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus && mounted) {
      final cart = Provider.of<CartProvider>(context, listen: false);
      final latestQty = cart.items[widget.product.id]?.quantity ?? 0;
      _syncControllerText(latestQty);
    }
  }

  void _syncControllerText(int targetQty) {
    final targetText = targetQty > 0 ? targetQty.toString() : '';
    if (_quantityController.text != targetText) {
      if (targetText.isEmpty) {
        _quantityController.clear();
      } else {
        _quantityController.value = TextEditingValue(
          text: targetText,
          selection: TextSelection.collapsed(offset: targetText.length),
        );
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cart = Provider.of<CartProvider>(context);
    final currentQty = cart.items[widget.product.id]?.quantity ?? 0;
    if (currentQty != _lastSyncedCartQty &&
        (!_focusNode.hasFocus || currentQty == 0)) {
      _lastSyncedCartQty = currentQty;
      _syncControllerText(currentQty);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  void _setCartQty(int qty) {
    final safeQty = qty < 0 ? 0 : qty;
    Provider.of<CartProvider>(context, listen: false)
        .addItem(widget.product, safeQty);
    _lastSyncedCartQty = safeQty;
    _syncControllerText(safeQty);
  }

  void _updateQuantity(String value) {
    if (value.isEmpty) return;
    final qty = int.tryParse(value);
    if (qty != null && qty >= 0) {
      _lastSyncedCartQty = qty;
      Provider.of<CartProvider>(context, listen: false)
          .addItem(widget.product, qty);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final cart = Provider.of<CartProvider>(context);
    final inCart = cart.items.containsKey(widget.product.id);
    final int currentQty =
        inCart ? cart.items[widget.product.id]!.quantity : 0;

    final bool isStaff = StockStatusBadge.isStaffUser();
    final bool showOutOfStockStyle = isStaff && widget.product.isOutOfStock;
    final double stock = widget.product.effectiveStock;
    final bool exceedsStock = isStaff && currentQty > 0 && currentQty > stock;
    final double shortage =
        exceedsStock ? (currentQty - (stock > 0 ? stock : 0.0)) : 0.0;

    final bool wholesaleActive = widget.product.piecesPerCarton > 0 &&
        currentQty >= widget.product.piecesPerCarton &&
        widget.product.pricePerCarton > 0;

    final accentColor = isDark ? _indigo400 : _indigo600;
    final titleColor = showOutOfStockStyle
        ? cs.onSurfaceVariant
        : cs.onSurface;
    final mutedTextColor = cs.onSurfaceVariant;
    final cardSurface = isDark ? const Color(0xFF1E293B) : Colors.white;
    final outBorder =
        isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFECACA);
    final neutralBorder =
        isDark ? Colors.white.withValues(alpha: 0.1) : const Color(0xFFE2E8F0);
    final Color borderColor = currentQty > 0
        ? accentColor
        : showOutOfStockStyle
            ? outBorder
            : neutralBorder;

    return Card(
      elevation: 0,
      color: cardSurface,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: borderColor,
          width: currentQty > 0 ? 1.5 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Opacity(
                  opacity: showOutOfStockStyle ? 0.65 : 1.0,
                  child: Container(
                    width: 56,
                    height: 56,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: showOutOfStockStyle
                          ? (isDark
                              ? const Color(0xFF450A0A)
                              : const Color(0xFFFEF2F2))
                          : accentColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: widget.product.imageUrl != null &&
                            widget.product.imageUrl!.isNotEmpty
                        ? CachedNetworkImage(
                            imageUrl: widget.product.imageUrl!,
                            fit: BoxFit.cover,
                            placeholder: (_, __) => const Center(
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            errorWidget: (_, __, ___) => Icon(
                              Icons.inventory_2_outlined,
                              color: mutedTextColor,
                            ),
                          )
                        : Icon(
                            Icons.inventory_2_outlined,
                            color: showOutOfStockStyle
                                ? cs.error
                                : accentColor,
                            size: 28,
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              widget.product.name,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                                color: titleColor,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          if (isStaff) ...[
                            const SizedBox(width: 8),
                            StockStatusBadge(
                              product: widget.product,
                              forceStaffView: true,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (widget.product.reference != null &&
                              widget.product.reference!.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? const Color(0xFF0F172A)
                                    : const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                widget.product.reference!,
                                style: TextStyle(
                                  color: mutedTextColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          if (widget.product.brand != null &&
                              widget.product.brand!.isNotEmpty)
                            Text(
                              widget.product.brand!,
                              style: TextStyle(
                                color: accentColor,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          Text(
                            '• ${l10n.coulissage(widget.product.piecesPerCarton)}',
                            style: TextStyle(
                              color: mutedTextColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.retailPrice(
                          formatCurrency(widget.product.pricePerUnit),
                        ),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: mutedTextColor,
                          fontWeight: wholesaleActive
                              ? FontWeight.normal
                              : FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.wholesalePrice(
                          formatCurrency(widget.product.pricePerCarton),
                        ),
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                          color: wholesaleActive
                              ? (isDark
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFF059669))
                              : accentColor,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  height: 44,
                  decoration: BoxDecoration(
                    color: currentQty > 0
                        ? accentColor.withValues(alpha: 0.14)
                        : (isDark
                            ? const Color(0xFF0F172A)
                            : const Color(0xFFF8FAFC)),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: currentQty > 0
                          ? accentColor
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.14)
                              : const Color(0xFFCBD5E1)),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        onPressed: currentQty <= 0
                            ? null
                            : () => _setCartQty(currentQty - 1),
                        icon: const Icon(Icons.remove_rounded, size: 18),
                        color: accentColor,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 42,
                        ),
                      ),
                      SizedBox(
                        width: 48,
                        child: TextField(
                          controller: _quantityController,
                          focusNode: _focusNode,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                            color: titleColor,
                          ),
                          decoration: InputDecoration(
                            hintText: '0',
                            hintStyle: TextStyle(color: mutedTextColor),
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          onChanged: _updateQuantity,
                        ),
                      ),
                      IconButton(
                        onPressed: () => _setCartQty(currentQty + 1),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        color: accentColor,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 42,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (exceedsStock)
              Padding(
                padding: const EdgeInsets.only(top: 10.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF450A0A)
                        : const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isDark
                          ? const Color(0xFF7F1D1D)
                          : const Color(0xFFFECACA),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: isDark
                            ? const Color(0xFFFCA5A5)
                            : const Color(0xFFDC2626),
                        size: 15,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.stockExceedsWarning(
                            StockStatusBadge.formatStockNumber(shortage),
                          ),
                          style: TextStyle(
                            color: isDark
                                ? const Color(0xFFFECACA)
                                : const Color(0xFFB91C1C),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (widget.product.piecesPerCarton > 0 &&
                widget.product.pricePerCarton <
                    (widget.product.pricePerUnit *
                        widget.product.piecesPerCarton))
              Padding(
                padding: const EdgeInsets.only(top: 10.0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF431407)
                        : const Color(0xFFFFF7ED),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.stars,
                        color: isDark
                            ? const Color(0xFFFDBA74)
                            : const Color(0xFFEA580C),
                        size: 15,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          l10n.bestPriceAlert(widget.product.piecesPerCarton),
                          style: TextStyle(
                            color: isDark
                                ? const Color(0xFFFED7AA)
                                : const Color(0xFFC2410C),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
