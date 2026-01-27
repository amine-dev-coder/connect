import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';

class CashCountingScreen extends StatefulWidget {
  final String title;
  final Function(double total, Map<int, int> counts, String? reason) onConfirm;
  final bool showExpectedBalance;
  final double? expectedBalance;

  const CashCountingScreen({
    super.key,
    required this.title,
    required this.onConfirm,
    this.showExpectedBalance = false,
    this.expectedBalance,
  });

  @override
  State<CashCountingScreen> createState() => _CashCountingScreenState();
}

class _CashCountingScreenState extends State<CashCountingScreen> {
  final Map<int, int> _counts = {
    2000: 0,
    1000: 0,
    500: 0,
    200: 0,
    100: 0,
    50: 0,
    20: 0,
    10: 0,
    5: 0,
  };

  final Map<int, TextEditingController> _controllers = {};

  // Removed discrepancy logic - strict mode only

  @override
  void initState() {
    super.initState();
    for (var den in _counts.keys) {
      _controllers[den] = TextEditingController();
    }
  }

  @override
  void dispose() {
    for (var controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  double get _totalAmount {
    double total = 0;
    _counts.forEach((den, count) {
      total += den * count;
    });
    return total;
  }

  void _updateCount(int denomination, String value) {
    setState(() {
      _counts[denomination] = int.tryParse(value) ?? 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sortedDenominations = _counts.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        centerTitle: true,
      ),
      body: Column(
        children: [
          if (widget.showExpectedBalance && widget.expectedBalance != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: Colors.blue.shade50,
              child: Column(
                children: [
                  Text(
                    'Solde attendu',
                    style: TextStyle(
                        color: Colors.blue.shade900,
                        fontWeight: FontWeight.w500),
                  ),
                  Text(
                    formatCurrency(widget.expectedBalance!),
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.blue.shade900,
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: sortedDenominations.length,
              separatorBuilder: (context, index) => const Divider(),
              itemBuilder: (context, index) {
                final den = sortedDenominations[index];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Text(
                          '$den ${l10n.currency}',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                      ),
                      const Text('×', style: TextStyle(fontSize: 20)),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _controllers[den],
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            hintText: '0',
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                          ),
                          onChanged: (val) => _updateCount(den, val),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: Text(
                          formatCurrency((den * _counts[den]!).toDouble()),
                          textAlign: TextAlign.end,
                          style:
                              const TextStyle(fontSize: 16, color: Colors.grey),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 10,
                    offset: const Offset(0, -5))
              ],
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'TOTAL:',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        formatCurrency(_totalAmount),
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          color: Theme.of(context).primaryColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () {
                        // Strict Mode: Check if expected balance exists and matches
                        if (widget.showExpectedBalance &&
                            widget.expectedBalance != null) {
                          if ((_totalAmount - widget.expectedBalance!).abs() >
                              0.01) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(l10n.balanceMismatch),
                                backgroundColor: Colors.red,
                              ),
                            );
                            return;
                          }
                        }

                        widget.onConfirm(_totalAmount, _counts, null);
                      },
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text(l10n.confirm,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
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
