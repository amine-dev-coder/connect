import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/cash_register_service.dart';
import '../utils/formatters.dart';
import '../l10n/app_localizations.dart';

class AdminCashArchiveScreen extends StatefulWidget {
  const AdminCashArchiveScreen({super.key});

  @override
  State<AdminCashArchiveScreen> createState() => _AdminCashArchiveScreenState();
}

class _AdminCashArchiveScreenState extends State<AdminCashArchiveScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _cashService = CashRegisterService();
  List<CashRegisterData> _allRegisters = [];
  bool _isLoading = true;
  bool _showOnlyDiscrepancies = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    final data = await _cashService.getAllRegisters();
    if (mounted) {
      setState(() {
        _allRegisters = data;
        _isLoading = false;
      });
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _reopenRegister(String registerId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Réouvrir la caisse ?'),
        content: const Text(
            'Ceci permettra au chauffeur de modifier ses transactions à nouveau.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('ANNULER')),
          ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('RÉOUVRIR')),
        ],
      ),
    );

    if (confirmed == true) {
      await _cashService.reopenRegister(registerId);
      _loadData();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Archive des Caisses'),
        actions: [
          IconButton(
            icon: Icon(_showOnlyDiscrepancies
                ? Icons.filter_alt
                : Icons.filter_alt_off),
            tooltip: 'Afficher uniquement les écarts',
            onPressed: () {
              setState(() {
                _showOnlyDiscrepancies = !_showOnlyDiscrepancies;
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadData,
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Quotidien'),
            Tab(text: 'Hebdo'),
            Tab(text: 'Mensuel'),
          ],
        ),
      ),
      body: Column(
        children: [
          Container(
            color: Theme.of(context).primaryColor.withOpacity(0.05),
            child: SwitchListTile(
              secondary: Icon(Icons.warning_amber_rounded,
                  color: _showOnlyDiscrepancies ? Colors.orange : Colors.grey),
              title: const Text('Afficher uniquement les jours avec écarts',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
              value: _showOnlyDiscrepancies,
              onChanged: (val) {
                setState(() {
                  _showOnlyDiscrepancies = val;
                });
              },
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildDailyList(),
                      _buildAggregatedList('weekly'),
                      _buildAggregatedList('monthly'),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildDailyList() {
    var list = _allRegisters;
    if (_showOnlyDiscrepancies) {
      list = list.where((reg) {
        final hasReason = reg.discrepancyReason != null;
        final hasDiff = reg.isClosed &&
            (reg.expectedBalance - (reg.actualClosingBalance ?? 0)).abs() > 0.1;
        return hasReason || hasDiff;
      }).toList();
    }

    if (list.isEmpty) {
      return Center(
          child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off, size: 64, color: Colors.grey.shade400),
          const SizedBox(height: 16),
          Text(
            _showOnlyDiscrepancies
                ? 'Aucun écart trouvé.'
                : 'Aucune archive disponible',
            style: const TextStyle(color: Colors.grey),
          ),
        ],
      ));
    }

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: list.length,
      itemBuilder: (context, index) {
        final reg = list[index];
        return Card(
          elevation: 2,
          margin: const EdgeInsets.only(bottom: 12),
          child: ExpansionTile(
            title: Text(
                '${reg.driverName ?? 'Driver'} - ${DateFormat('yyyy-MM-dd').format(reg.date)}'),
            subtitle: Text(
                'Balance: ${formatCurrency(reg.actualClosingBalance ?? reg.expectedBalance)}'),
            trailing: reg.isClosed
                ? Chip(
                    label: const Text('Fermé',
                        style: TextStyle(color: Colors.white, fontSize: 10)),
                    backgroundColor: Colors.red)
                : Chip(
                    label: const Text('Ouvert',
                        style: TextStyle(color: Colors.white, fontSize: 10)),
                    backgroundColor: Colors.green),
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildDataRow(
                        'Ouverture', formatCurrency(reg.openingBalance)),
                    _buildDataRow('Entrées', formatCurrency(reg.totalInflows),
                        color: Colors.green),
                    _buildDataRow(
                        'Sorties', '-${formatCurrency(reg.totalOutflows)}',
                        color: Colors.red),
                    _buildDataRow(
                        'Attendu', formatCurrency(reg.expectedBalance),
                        isBold: true),
                    if (reg.isClosed) ...[
                      _buildDataRow('Réel (compté)',
                          formatCurrency(reg.actualClosingBalance ?? 0),
                          isBold: true),
                      if (reg.discrepancyReason != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text('Motif écart: ${reg.discrepancyReason}',
                              style: const TextStyle(
                                  color: Colors.orange,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12)),
                        ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => _reopenRegister(reg.id),
                          icon: const Icon(Icons.lock_open),
                          label: const Text('RÉOUVRIR LA CAISSE'),
                        ),
                      ),
                    ],
                  ],
                ),
              )
            ],
          ),
        );
      },
    );
  }

  Widget _buildAggregatedList(String type) {
    if (_allRegisters.isEmpty)
      return const Center(child: Text('Aucune archive disponible'));

    var list = _allRegisters;
    if (_showOnlyDiscrepancies) {
      list = list.where((reg) {
        final hasReason = reg.discrepancyReason != null;
        final hasDiff = reg.isClosed &&
            (reg.expectedBalance - (reg.actualClosingBalance ?? 0)).abs() > 0.1;
        return hasReason || hasDiff;
      }).toList();
    }

    if (list.isEmpty) {
      return Center(
          child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off, size: 64, color: Colors.grey.shade400),
          const SizedBox(height: 16),
          Text(
            _showOnlyDiscrepancies
                ? 'Aucun écart trouvé pour cette période.'
                : 'Aucune archive disponible',
            style: const TextStyle(color: Colors.grey),
          ),
        ],
      ));
    }

    // Grouping
    final Map<String, List<CashRegisterData>> groups = {};
    for (var reg in list) {
      String key;
      if (type == 'weekly') {
        final weekNum =
            (reg.date.day / 7).ceil(); // Simple week approx or use ISO week
        key = "Semaine $weekNum, ${DateFormat('MMM yyyy').format(reg.date)}";
      } else {
        key = DateFormat('MMMM yyyy').format(reg.date);
      }
      groups.putIfAbsent(key, () => []).add(reg);
    }

    final keys = groups.keys.toList();

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: keys.length,
      itemBuilder: (context, index) {
        final key = keys[index];
        final groupRegs = groups[key]!;

        final totalIn =
            groupRegs.fold<double>(0.0, (sum, r) => sum + r.totalInflows);
        final totalOut =
            groupRegs.fold<double>(0.0, (sum, r) => sum + r.totalOutflows);
        final totalExpected =
            groupRegs.fold<double>(0.0, (sum, r) => sum + r.expectedBalance);

        return Card(
          elevation: 2,
          margin: const EdgeInsets.only(bottom: 12),
          child: ExpansionTile(
            title:
                Text(key, style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text('Total Entrées: ${formatCurrency(totalIn)}'),
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _buildDataRow(
                        'Nombre de caisses', groupRegs.length.toString()),
                    _buildDataRow('Total Entrées', formatCurrency(totalIn),
                        color: Colors.green),
                    _buildDataRow(
                        'Total Sorties', '-${formatCurrency(totalOut)}',
                        color: Colors.red),
                    const Divider(),
                    _buildDataRow(
                        'Balance Totale', formatCurrency(totalExpected),
                        isBold: true),
                  ],
                ),
              )
            ],
          ),
        );
      },
    );
  }

  Widget _buildDataRow(String label, String value,
      {Color? color, bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text(value,
              style: TextStyle(
                  color: color,
                  fontWeight: isBold ? FontWeight.bold : FontWeight.normal)),
        ],
      ),
    );
  }
}
