import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/cash_register_service.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import 'cash_counting_screen.dart';

class CashRegisterScreen extends StatefulWidget {
  const CashRegisterScreen({super.key});

  @override
  State<CashRegisterScreen> createState() => _CashRegisterScreenState();
}

class _CashRegisterScreenState extends State<CashRegisterScreen> {
  final _cashService = CashRegisterService();
  CashRegisterData? _register;
  bool _isLoading = true;
  final _today = DateTime.now();

  @override
  void initState() {
    super.initState();
    _loadRegister();
  }

  Future<void> _loadRegister() async {
    setState(() => _isLoading = true);
    final data = await _cashService.getRegisterForDate(_today);
    if (mounted) {
      setState(() {
        _register = data;
        _isLoading = false;
      });
    }
  }

  Future<void> _setOpeningBalance() async {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => CashCountingScreen(
          title: 'Ouverture de la caisse',
          onConfirm: (total, counts, reason) async {
            await _cashService.setOpeningBalance(_today, total);
            if (mounted) {
              Navigator.pop(context); // Back from counting screen
              _loadRegister();
            }
          },
        ),
      ),
    );
  }

  Future<void> _addExpense() async {
    if (_register == null) return;
    final titleController = TextEditingController();
    final amountController = TextEditingController();

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add Expense'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              decoration: const InputDecoration(
                labelText: 'Expense Name (e.g., Fuel)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: amountController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Amount (DZD)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final amount = double.tryParse(amountController.text);
              if (amount != null && titleController.text.isNotEmpty) {
                Navigator.pop(context, {
                  'title': titleController.text,
                  'amount': amount,
                });
              }
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );

    if (result != null) {
      await _cashService.addTransaction(
          _register!.id, result['title'], result['amount'], false, 'expense');
      _loadRegister();
    }
  }

  Future<void> _closeRegister() async {
    if (_register == null) return;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => CashCountingScreen(
          title: 'Fermeture de la caisse',
          showExpectedBalance: true,
          expectedBalance: _register!.expectedBalance,
          onConfirm: (total, counts, reason) async {
            await _cashService.closeRegister(_register!.id, total, reason);
            if (mounted) {
              Navigator.pop(context); // Back from counting screen
              _loadRegister();
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    // If opening balance not set, force user to set it
    if (_register != null &&
        _register!.openingBalance == 0 &&
        _register!.transactions.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Cash Register')),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.account_balance_wallet_outlined,
                  size: 64, color: Colors.grey),
              const SizedBox(height: 24),
              const Text('Start your day',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _setOpeningBalance,
                child: const Text('Set Opening Balance'),
              ),
            ],
          ),
        ),
      );
    }

    final reg = _register!;
    final difference = (reg.actualClosingBalance ?? 0) - reg.expectedBalance;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cash Register'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
      ),
      backgroundColor: Colors.grey[100],
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Header Summary
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 4))
                ],
              ),
              child: Column(
                children: [
                  Text('Current Balance',
                      style: TextStyle(color: Colors.grey[600])),
                  const SizedBox(height: 8),
                  Text(
                    formatCurrency(reg.expectedBalance),
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).primaryColor,
                    ),
                  ),
                  if (reg.isClosed) ...[
                    const Divider(height: 32),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Actual Cash:',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        Text(formatCurrency(reg.actualClosingBalance ?? 0),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                      ],
                    ),
                    if (difference != 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Difference:',
                              style: TextStyle(color: Colors.red)),
                          Text(formatCurrency(difference),
                              style: const TextStyle(
                                  color: Colors.red,
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                      if (reg.discrepancyReason != null) ...[
                        const SizedBox(height: 8),
                        Text('Reason: ${reg.discrepancyReason}',
                            style: const TextStyle(
                                color: Colors.grey, fontSize: 12)),
                      ],
                    ],
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                          color: Colors.red[50],
                          borderRadius: BorderRadius.circular(8)),
                      child: const Text('REGISTER CLOSED',
                          style: TextStyle(
                              color: Colors.red, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Breakdown
            Row(
              children: [
                Expanded(
                  child: _buildMiniCard('Opening', reg.openingBalance,
                      Colors.blue[50]!, Colors.blue),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildMiniCard(
                      'In', reg.totalInflows, Colors.green[50]!, Colors.green),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildMiniCard('Out', reg.totalOutflows,
                      Colors.orange[50]!, Colors.orange),
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Transactions List
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Transactions',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey[800]),
              ),
            ),
            const SizedBox(height: 12),
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: reg.transactions.length,
              itemBuilder: (context, index) {
                // Show newest first
                final tx =
                    reg.transactions[reg.transactions.length - 1 - index];
                return Card(
                  elevation: 0,
                  margin: const EdgeInsets.only(bottom: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: Colors.grey.shade200)),
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tx.isInflow
                            ? Colors.green.withOpacity(0.1)
                            : Colors.red.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _getIconForType(tx.type),
                        color: tx.isInflow ? Colors.green : Colors.red,
                        size: 20,
                      ),
                    ),
                    title: Text(tx.title,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(DateFormat('HH:mm').format(tx.timestamp)),
                    trailing: Text(
                      '${tx.isInflow ? '+' : '-'} ${formatCurrency(tx.amount)}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: tx.isInflow ? Colors.green : Colors.red,
                      ),
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 80), // Space for FAB
          ],
        ),
      ),
      floatingActionButton: !reg.isClosed
          ? FloatingActionButton.extended(
              onPressed: _addExpense,
              label: const Text('Add Expense'),
              icon: const Icon(Icons.add),
              backgroundColor: Colors.orange,
            )
          : null,
      bottomNavigationBar: !reg.isClosed
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: ElevatedButton(
                  onPressed: _closeRegister,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.black,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('CLOSE REGISTER FOR TODAY',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildMiniCard(
      String label, double value, Color bgColor, Color textColor) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 12,
                  color: textColor.withOpacity(0.8),
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value.toStringAsFixed(0),
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.bold, color: textColor),
            ),
          ),
        ],
      ),
    );
  }

  IconData _getIconForType(String? type) {
    switch (type) {
      case 'food':
        return Icons.restaurant;
      case 'fuel':
        return Icons.local_gas_station;
      case 'sale':
        return Icons.shopping_bag;
      case 'delivery':
        return Icons.local_shipping;
      case 'expense':
        return Icons.money_off;
      default:
        return Icons.attach_money;
    }
  }
}
