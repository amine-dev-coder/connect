import 'package:flutter/material.dart';
import '../services/cash_register_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class CashRegisterHistoryScreen extends StatefulWidget {
  final String registerId;
  final String ownerName;
  final String driverId;

  const CashRegisterHistoryScreen({
    super.key,
    required this.registerId,
    required this.ownerName,
    required this.driverId,
  });

  @override
  State<CashRegisterHistoryScreen> createState() => _CashRegisterHistoryScreenState();
}

class _CashRegisterHistoryScreenState extends State<CashRegisterHistoryScreen> {
  final CashRegisterService _cashService = CashRegisterService();
  List<CashTransaction> _transactions = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final results = await _cashService.getTransactionsForRegister(
        widget.registerId,
        widget.driverId,
      );
      if (mounted) {
        setState(() {
          _transactions = results;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  double get _balance => _transactions.fold(
        0.0,
        (sum, t) => t.isInflow ? sum + t.amount : sum - t.amount,
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Caisse: ${widget.ownerName}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadData),
          _buildSummaryHeader(),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text('Erreur: $_error'))
                    : _buildTransactionList(),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryHeader() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        border: Border(
          bottom: BorderSide(color: Colors.grey.withValues(alpha: 0.1)),
        ),
      ),
      child: Column(
        children: [
          const Text(
            'Solde Actuel',
            style: TextStyle(color: Colors.grey, fontSize: 14),
          ),
          const SizedBox(height: 4),
          Text(
            formatCurrency(_balance),
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.blue.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${_transactions.length} Transactions',
              style: const TextStyle(
                fontSize: 12,
                color: Colors.blue,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransactionList() {
    if (_transactions.isEmpty) {
      return const Center(child: Text('Aucune transaction trouvée.'));
    }

    // Sort transactions by date descending for better readability
    final sortedTx = List<CashTransaction>.from(_transactions)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

    return ListView.builder(
      itemCount: sortedTx.length,
      padding: const EdgeInsets.only(bottom: 24),
      itemBuilder: (context, index) {
        final tx = sortedTx[index];
        return _buildTransactionTile(tx);
      },
    );
  }

  Widget _buildTransactionTile(CashTransaction tx) {
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Colors.grey.withValues(alpha: 0.05)),
        ),
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: tx.isInflow ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
          child: Icon(
            tx.isInflow ? Icons.arrow_downward : Icons.arrow_upward,
            color: tx.isInflow ? Colors.green : Colors.red,
            size: 20,
          ),
        ),
        title: Text(
          tx.title,
          style: const TextStyle(fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          '${tx.timestamp.day}/${tx.timestamp.month} à ${tx.timestamp.hour}:${tx.timestamp.minute.toString().padLeft(2, '0')}',
          style: const TextStyle(fontSize: 12, color: Colors.grey),
        ),
        trailing: Text(
          '${tx.isInflow ? "+" : "-"}${formatCurrency(tx.amount)}',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: tx.isInflow ? Colors.green : Colors.red,
          ),
        ),
      ),
    );
  }
}
