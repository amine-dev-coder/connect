import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class CashCountingScreen extends StatefulWidget {
  final String title;
  final Function(double total, Map<int, int> counts, String? reason) onConfirm;
  final bool showExpectedBalance;
  final double? expectedBalance;
  final bool requireExactMatch;

  const CashCountingScreen({
    super.key,
    required this.title,
    required this.onConfirm,
    this.showExpectedBalance = false,
    this.expectedBalance,
    this.requireExactMatch = false,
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
    2: 0,
    1: 0,
  };

  final Map<int, TextEditingController> _controllers = {};
  final TextEditingController _centimesController = TextEditingController();
  final TextEditingController _reasonController = TextEditingController();
  int _centimes = 0;
  bool _isSubmitting = false;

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
    _centimesController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  double get _totalAmount {
    int totalCents = _centimes;
    _counts.forEach((den, count) {
      totalCents += den * count * 100;
    });
    return totalCents / 100.0;
  }

  void _updateCount(int denomination, String value) {
    setState(() {
      _counts[denomination] = int.tryParse(value) ?? 0;
    });
  }

  void _updateCentimes(String value) {
    setState(() {
      final trimmed = value.trim();
      if (trimmed.isEmpty) {
        _centimes = 0;
        return;
      }
      if (trimmed.contains('.') || trimmed.contains(',')) {
        final d = double.tryParse(trimmed.replaceAll(',', '.')) ?? 0.0;
        _centimes = (d * 100).round().clamp(0, 99);
      } else {
        _centimes = (int.tryParse(trimmed) ?? 0).clamp(0, 99);
      }
    });
  }

  Future<void> _handleConfirm(bool hasDiscrepancy) async {
    if (widget.requireExactMatch && hasDiscrepancy) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Fermeture bloquée : le montant compté (${formatCurrency(_totalAmount)}) '
            'doit être strictement égal au solde attendu (${formatCurrency(widget.expectedBalance ?? 0)}).',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (hasDiscrepancy && _reasonController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.balanceMismatch),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      await widget.onConfirm(
        _totalAmount,
        _counts,
        _reasonController.text.isEmpty ? null : _reasonController.text,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error closing register: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sortedDenominations = _counts.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    final hasDiscrepancy =
        widget.showExpectedBalance &&
        widget.expectedBalance != null &&
        (_totalAmount * 100).round() != (widget.expectedBalance! * 100).round();

    return Scaffold(
      appBar: AppBar(title: Text(widget.title), centerTitle: true),
      body: Column(
        children: [
          const OfflineBanner(isAdmin: false),
          if (widget.showExpectedBalance && widget.expectedBalance != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              color: Colors.blue.shade50,
              child: Column(
                children: [
                  Text(
                    l10n.expectedBalance,
                    style: TextStyle(
                      color: Colors.blue.shade900,
                      fontWeight: FontWeight.w500,
                    ),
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
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                ...sortedDenominations.map((den) {
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8.0),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                '$den ${l10n.currency}',
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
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
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                ),
                                onChanged: (val) => _updateCount(den, val),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              flex: 3,
                              child: Text(
                                formatCurrency(
                                  (den * _counts[den]!).toDouble(),
                                ),
                                textAlign: TextAlign.end,
                                style: const TextStyle(
                                  fontSize: 16,
                                  color: Colors.grey,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(),
                    ],
                  );
                }).toList(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                  child: Row(
                    children: [
                      const Expanded(
                        flex: 2,
                        child: Text(
                          'Centimes',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const Text('+', style: TextStyle(fontSize: 20)),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _centimesController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                            hintText: '0..99',
                            border: OutlineInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          onChanged: _updateCentimes,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: Text(
                          formatCurrency(_centimes / 100.0),
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 16,
                            color: Colors.grey,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                if (hasDiscrepancy && widget.requireExactMatch) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.red.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Correspondance stricte requise',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.red,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Écart actuel : ${formatCurrency(_totalAmount - (widget.expectedBalance ?? 0))}. '
                          'Vérifiez votre comptage ou enregistrez les ventes / dépenses manquantes avant de fermer la caisse.',
                          style: TextStyle(color: Colors.red.shade900, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ] else if (hasDiscrepancy) ...[
                  const SizedBox(height: 24),
                  Text(
                    l10n.discrepancyReason,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _reasonController,
                    decoration: InputDecoration(
                      hintText: '...',
                      border: const OutlineInputBorder(),
                      focusedBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: Colors.red),
                      ),
                      fillColor: Colors.red.shade50,
                      filled: true,
                    ),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 100), // Pushing the view up
                ],
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 10,
                  offset: const Offset(0, -5),
                ),
              ],
            ),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        l10n.total,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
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
                      onPressed: (_isSubmitting || (widget.requireExactMatch && hasDiscrepancy))
                          ? null
                          : () => _handleConfirm(hasDiscrepancy),
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        backgroundColor: hasDiscrepancy
                            ? (widget.requireExactMatch ? Colors.red.shade300 : Colors.orange)
                            : null,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: _isSubmitting
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              hasDiscrepancy
                                  ? (widget.requireExactMatch
                                      ? 'Montant non conforme'
                                      : l10n.confirmWithDifference)
                                  : l10n.confirm,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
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
