import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import '../models/profile.dart';
import '../models/enums.dart';
import '../services/profile_service.dart';

class PaymentConfirmationDialog extends StatefulWidget {
  final double totalAmount;
  final bool isDirectSale;
  final String? initialName;
  final String? initialPhone;

  const PaymentConfirmationDialog({
    super.key,
    required this.totalAmount,
    this.isDirectSale = false,
    this.initialName,
    this.initialPhone,
  });

  @override
  State<PaymentConfirmationDialog> createState() =>
      _PaymentConfirmationDialogState();
}

class _PaymentConfirmationDialogState extends State<PaymentConfirmationDialog> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _discountController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();

  String? _selectedCustomerId;
  double _discount = 0;
  double _paid = 0;

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.initialName ?? '';
    _phoneController.text = widget.initialPhone ?? '';
    _paid = widget.totalAmount; // Default to paid in full
    _amountController.text = widget.totalAmount.toStringAsFixed(0);
  }

  @override
  void dispose() {
    _amountController.dispose();
    _discountController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final double netPayable = widget.totalAmount - _discount;

    return AlertDialog(
      title:
          Text(widget.isDirectSale ? l10n.completeSale : l10n.confirmDelivery),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.isDirectSale) ...[
              Text(
                l10n.enterCustomerDetails,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Autocomplete<Profile>(
                optionsBuilder: (TextEditingValue textEditingValue) {
                  if (textEditingValue.text == '') {
                    return const Iterable<Profile>.empty();
                  }
                  return ProfileService().searchProfiles(textEditingValue.text,
                      role: UserRole.customer);
                },
                displayStringForOption: (Profile option) => option.name,
                onSelected: (Profile selection) {
                  setState(() {
                    _nameController.text = selection.name;
                    _phoneController.text = selection.phone ?? '';
                    _selectedCustomerId = selection.id;
                  });
                },
                optionsViewBuilder: (context, onSelected, options) {
                  return Align(
                    alignment: Alignment.topLeft,
                    child: Material(
                      elevation: 4,
                      child: Container(
                        width: 300,
                        constraints: const BoxConstraints(maxHeight: 200),
                        child: ListView.builder(
                          padding: EdgeInsets.zero,
                          shrinkWrap: true,
                          itemCount: options.length,
                          itemBuilder: (BuildContext context, int index) {
                            final Profile option = options.elementAt(index);
                            return ListTile(
                              title: Text(option.name),
                              subtitle: Text(option.phone ?? ''),
                              onTap: () => onSelected(option),
                            );
                          },
                        ),
                      ),
                    ),
                  );
                },
                fieldViewBuilder:
                    (context, controller, focusNode, onEditingComplete) {
                  // If we already have a name from init, but controller is empty, sync once
                  if (controller.text.isEmpty &&
                      _nameController.text.isNotEmpty) {
                    controller.text = _nameController.text;
                  }
                  return TextField(
                    controller: controller,
                    focusNode: focusNode,
                    onChanged: (val) => _nameController.text = val,
                    decoration: InputDecoration(
                      labelText: l10n.name,
                      prefixIcon: const Icon(Icons.person_outline),
                      border: const OutlineInputBorder(),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: l10n.phone,
                  prefixIcon: const Icon(Icons.phone_outlined),
                  border: const OutlineInputBorder(),
                ),
              ),
              const Divider(height: 32),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${l10n.total}:'),
                Text(formatCurrency(widget.totalAmount),
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _discountController,
              decoration: InputDecoration(
                labelText: l10n.discountAmount,
                prefixIcon: const Icon(Icons.discount_outlined),
                border: const OutlineInputBorder(),
              ),
              keyboardType: TextInputType.number,
              onChanged: (value) {
                setState(() {
                  _discount = double.tryParse(value) ?? 0;
                });
              },
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(l10n.netToPay,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                Text(formatCurrency(netPayable),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.blue,
                        fontSize: 18)),
              ],
            ),
            const Divider(height: 32),

            // Fast Options
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.pop(context, {
                        'paid': netPayable,
                        'discount': _discount,
                        'name': _nameController.text,
                        'phone': _phoneController.text,
                        'customerId': _selectedCustomerId,
                      });
                    },
                    style:
                        OutlinedButton.styleFrom(foregroundColor: Colors.green),
                    child: Text(l10n.paidInFull),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.pop(context, {
                        'paid': 0.0,
                        'discount': _discount,
                        'name': _nameController.text,
                        'phone': _phoneController.text,
                        'customerId': _selectedCustomerId,
                      });
                    },
                    style:
                        OutlinedButton.styleFrom(foregroundColor: Colors.red),
                    child: Text(l10n.paidNothing),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amountController,
              decoration: InputDecoration(
                labelText: l10n.paidAmount,
                prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                border: const OutlineInputBorder(),
              ),
              keyboardType: TextInputType.number,
              onChanged: (value) {
                _paid = double.tryParse(value) ?? 0;
              },
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.pop(context, {
                    'paid': _paid,
                    'discount': _discount,
                    'name': _nameController.text,
                    'phone': _phoneController.text,
                    'customerId': _selectedCustomerId,
                  });
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text(l10n.confirmOrder,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
