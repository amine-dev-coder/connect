import 'package:flutter/material.dart';
import '../services/cash_register_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class TransferOnCloseScreen extends StatefulWidget {
  final CashRegisterData currentRegister;
  final double actualBalance;
  final String? discrepancyReason;

  const TransferOnCloseScreen({
    super.key,
    required this.currentRegister,
    required this.actualBalance,
    this.discrepancyReason,
  });

  @override
  State<TransferOnCloseScreen> createState() => _TransferOnCloseScreenState();
}

class _TransferOnCloseScreenState extends State<TransferOnCloseScreen> {
  final _cashService = CashRegisterService();
  bool _isProcessing = false;
  late double _liveExpectedBalance;

  @override
  void initState() {
    super.initState();
    _liveExpectedBalance = widget.currentRegister.expectedBalance;
    _refreshLiveBalance();
  }

  Future<void> _refreshLiveBalance() async {
    try {
      final live = await _cashService.getLiveRegisterBalance(
        widget.currentRegister.id,
      );
      if (mounted) {
        setState(() => _liveExpectedBalance = live);
      }
    } catch (_) {}
  }

  bool _matchesBalance(double expected) {
    final countedCents = (widget.actualBalance * 100).round();
    final expectedCents = (expected * 100).round();
    return countedCents == expectedCents;
  }

  bool get _isStrictMatch => _matchesBalance(_liveExpectedBalance);

  Future<void> _processFinalClosure() async {
    setState(() => _isProcessing = true);

    try {
      final live = await _cashService.getLiveRegisterBalance(
        widget.currentRegister.id,
      );
      if (mounted) {
        setState(() => _liveExpectedBalance = live);
      }

      if (!_matchesBalance(live)) {
        if (mounted) {
          setState(() => _isProcessing = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Écart détecté : le montant compté (${formatCurrency(widget.actualBalance)}) '
                'doit être strictement égal au solde attendu en direct (${formatCurrency(live)}).',
              ),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      await _cashService.closeDriverRegisterStrict(
        registerId: widget.currentRegister.id,
        countedAmount: widget.actualBalance,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Caisse clôturée et solde transféré vers la caisse Admin.'),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context, true); // Return success to parent
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clôture & Remise Immédiate'),
        automaticallyImplyLeading: true,
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _refreshLiveBalance),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildSummaryCard(),
                  const SizedBox(height: 24),
                  const Text(
                    'Clôture Stricte & Transfert Automatique',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
            const SizedBox(height: 8),
            Text(
              _isStrictMatch
                  ? 'Le montant compté correspond exactement au solde système. Votre caisse sera immédiatement clôturée et le solde transféré vers la Caisse Admin permanente.'
                  : 'Écart détecté (${formatCurrency(widget.actualBalance - _liveExpectedBalance)}). Veuillez recompter ou enregistrer les opérations manquantes.',
              style: TextStyle(color: _isStrictMatch ? Colors.grey[700] : Colors.red),
            ),
            const SizedBox(height: 32),
            ElevatedButton(
              onPressed: (_isProcessing || !_isStrictMatch) ? null : _processFinalClosure,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: _isStrictMatch ? Colors.green : Colors.grey,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: _isProcessing
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Clôturer & Transférer vers la Caisse Admin',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    ),
  ],
),
    );
  }

  Widget _buildSummaryCard() {
    return Card(
      color: Theme.of(context).primaryColor.withValues(alpha: 0.05),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          children: [
            const Text('Montant Compté (Strict)'),
            const SizedBox(height: 8),
            Text(
              formatCurrency(widget.actualBalance),
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.bold,
                color: _isStrictMatch ? Colors.green : Colors.red,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Solde attendu (en direct) : ${formatCurrency(_liveExpectedBalance)}',
              style: TextStyle(color: Colors.grey[700], fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}
