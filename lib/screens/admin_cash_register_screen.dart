import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/expense_category.dart';
import '../services/cash_register_service.dart';
import '../services/connectivity_service.dart';
import '../services/expense_category_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import 'admin_cash_archive_screen.dart';
import 'sync_status_screen.dart';
import 'transfer_cash_screen.dart';

class AdminCashRegisterScreen extends StatefulWidget {
  const AdminCashRegisterScreen({super.key});

  @override
  State<AdminCashRegisterScreen> createState() =>
      _AdminCashRegisterScreenState();
}

class _AdminCashRegisterScreenState extends State<AdminCashRegisterScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  final _cashService = CashRegisterService();
  CashRegisterData? _register;
  bool _isAuthorizedAdmin = false;
  bool _isLoading = true;
  bool _isInitializing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _checkRoleAndLoad();
  }

  void _checkRoleAndLoad() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    if (role == 'admin') {
      _isAuthorizedAdmin = true;
      _loadRegister();
    } else {
      _isAuthorizedAdmin = false;
      _isLoading = false;
    }
  }

  Future<void> _loadRegister() async {
    if (!_isAuthorizedAdmin) return;
    final cached = await _cashService.getCachedAdminRegister();
    if (cached != null && mounted) {
      setState(() {
        _register = cached;
        _isLoading = false;
        _error = null;
      });
    } else {
      setState(() => _isLoading = true);
    }

    try {
      final data = await _cashService.getAdminRegister();
      if (mounted) {
        setState(() {
          _register = data;
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e) {
      debugPrint('Error loading register: $e');
      if (mounted) {
        setState(() {
          _error = e.toString().replaceAll('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  Future<bool> _ensureOnline(String actionLabel) async {
    if (await ConnectivityService().isConnected()) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Connexion Internet requise pour $actionLabel.'),
          backgroundColor: _amber600,
        ),
      );
    }
    return false;
  }

  Future<void> _initializeAdminRegister() async {
    if (!await _ensureOnline('initialiser la caisse Admin')) return;
    setState(() => _isInitializing = true);
    try {
      await _cashService.initAdminRegister();
      await _loadRegister();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Caisse Admin permanente initialisée avec succès.'),
            backgroundColor: _emerald600,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isInitializing = false);
    }
  }

  double? _parseAmount(String raw) {
    final clean = raw.trim().replaceAll(' ', '').replaceAll(',', '.');
    return double.tryParse(clean);
  }

  Future<void> _addExpense() async {
    if (_register == null) return;
    if (!await _ensureOnline('enregistrer une dépense')) return;
    if (!mounted) return;

    final titleController = TextEditingController();
    final amountController = TextEditingController();

    try {
      final categoryService = ExpenseCategoryService();
      final categoriesFuture = categoryService.getActiveCategories();
      String? selectedCategoryId;

      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) {
          return FutureBuilder<List<ExpenseCategory>>(
            future: categoriesFuture,
            builder: (futureContext, snapshot) {
              return StatefulBuilder(
                builder: (stateContext, setDialogState) {
                  return AlertDialog(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    title: const Text('Nouvelle dépense caisse'),
                    content: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (snapshot.connectionState ==
                              ConnectionState.waiting)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 14),
                              child: CircularProgressIndicator(),
                            )
                          else if (snapshot.hasError)
                            const Padding(
                              padding: EdgeInsets.only(bottom: 14),
                              child: Text(
                                'Erreur lors du chargement des catégories.',
                                style: TextStyle(color: _crimson600),
                              ),
                            )
                          else if (snapshot.hasData &&
                              snapshot.data!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: DropdownButtonFormField<String>(
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Catégorie *',
                                  border: OutlineInputBorder(),
                                ),
                                initialValue: selectedCategoryId ??
                                    snapshot.data!.first.id,
                                items: snapshot.data!
                                    .map(
                                      (c) => DropdownMenuItem(
                                        value: c.id,
                                        child: Text(
                                          c.name,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (val) =>
                                    setDialogState(() => selectedCategoryId = val),
                              ),
                            ),
                          TextField(
                            controller: titleController,
                            decoration: const InputDecoration(
                              labelText: 'Motif / Description (optionnel)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: amountController,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Montant (DA) *',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('Annuler'),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _slate900,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          final catId = selectedCategoryId ??
                              (snapshot.hasData && snapshot.data!.isNotEmpty
                                  ? snapshot.data!.first.id
                                  : null);
                          if (catId == null) {
                            ScaffoldMessenger.of(stateContext).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Veuillez sélectionner une catégorie.',
                                ),
                              ),
                            );
                            return;
                          }
                          final amount = _parseAmount(amountController.text);
                          if (amount == null || amount <= 0) {
                            ScaffoldMessenger.of(stateContext).showSnackBar(
                              const SnackBar(
                                content: Text('Montant invalide.'),
                              ),
                            );
                            return;
                          }
                          Navigator.pop(dialogContext, {
                            'title': titleController.text.trim(),
                            'amount': amount,
                            'categoryId': catId,
                          });
                        },
                        child: const Text('Valider'),
                      ),
                    ],
                  );
                },
              );
            },
          );
        },
      );

      if (result != null) {
        await _cashService.addTransaction(
          _register!.id,
          result['title'],
          result['amount'],
          false,
          'expense',
          false,
          null,
          result['categoryId'],
        );
        await _loadRegister();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur ajout dépense : $e'),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      titleController.dispose();
      amountController.dispose();
    }
  }

  Future<void> _addInflow() async {
    if (_register == null) return;
    if (!await _ensureOnline('ajouter une entrée caisse')) return;
    if (!mounted) return;

    final titleController = TextEditingController();
    final amountController = TextEditingController();

    try {
      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Text('Entrée de fonds'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                decoration: const InputDecoration(
                  labelText: 'Motif de l\'entrée *',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Montant (DA) *',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _emerald600,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final amount = _parseAmount(amountController.text);
                if (amount != null &&
                    amount > 0 &&
                    titleController.text.trim().isNotEmpty) {
                  Navigator.pop(dialogContext, {
                    'title': titleController.text.trim(),
                    'amount': amount,
                  });
                }
              },
              child: const Text('Ajouter'),
            ),
          ],
        ),
      );

      if (result != null) {
        await _cashService.addTransaction(
          _register!.id,
          result['title'],
          result['amount'],
          true,
          null,
          true,
          'money income',
        );
        await _loadRegister();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erreur : $e'),
            backgroundColor: _crimson600,
          ),
        );
      }
    } finally {
      titleController.dispose();
      amountController.dispose();
    }
  }

  Future<void> _navigateToTransfer() async {
    if (_register == null) return;
    if (!await _ensureOnline('transférer des fonds')) return;
    if (!mounted) return;
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => TransferCashScreen(currentRegister: _register!),
      ),
    );
    if (result == true) {
      _loadRegister();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(title: const Text('Caisse Admin')),
        body: const Center(
          child: Text(
            'Accès réservé à l\'administrateur',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      );
    }

    if (_isLoading) {
      return Scaffold(
        backgroundColor: bgColor,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_register == null) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(
          title: const Text(
            'Caisse Admin',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
          ),
          backgroundColor: isDark ? _slate900 : Colors.white,
          foregroundColor: isDark ? Colors.white : _slate900,
          elevation: 0,
        ),
        body: Column(
          children: [
            OfflineBanner(isAdmin: true, onReconnect: _loadRegister),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _error != null
                            ? Icons.error_outline_rounded
                            : Icons.account_balance_wallet_outlined,
                        size: 58,
                        color: _error != null ? _crimson600 : _indigo600,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        _error != null
                            ? 'Impossible de charger la caisse Admin.'
                            : 'Aucune caisse Admin permanente initialisée.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _error ??
                            'Initialisez la caisse Admin permanente pour centraliser les remises des livreurs.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _error != null
                              ? _crimson600
                              : const Color(0xFF64748B),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 22),
                      if (_error == null)
                        ElevatedButton.icon(
                          onPressed: _isInitializing
                              ? null
                              : _initializeAdminRegister,
                          icon: _isInitializing
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.add_business_outlined),
                          label: const Text('Initialiser la Caisse Admin'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _slate900,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 13,
                            ),
                          ),
                        ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _loadRegister,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Actualiser'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final reg = _register!;
    final difference = (reg.actualClosingBalance ?? 0) - reg.expectedBalance;

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: const Text(
          'Caisse Admin',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Archive & Clôtures Caisses',
            icon: const Icon(Icons.history_rounded),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const AdminCashArchiveScreen(),
              ),
            ),
          ),
          IconButton(
            tooltip: 'État de synchronisation',
            icon: const Icon(Icons.sync_rounded),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SyncStatusScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loadRegister,
          ),
        ],
      ),
      body: Column(
        children: [
          OfflineBanner(isAdmin: true, onReconnect: _loadRegister),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadRegister,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [_slate900, _slate800],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'SOLDE CUMULÉ CAISSE ADMIN',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.7,
                                  color: Color(0xFF94A3B8),
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: (reg.isClosed
                                        ? _crimson600
                                        : _emerald600)
                                    .withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                reg.isClosed ? 'Clôturée' : 'Ouverte',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: reg.isClosed
                                      ? const Color(0xFFFCA5A5)
                                      : const Color(0xFF34D399),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          formatCurrency(reg.expectedBalance),
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: _buildMiniStat(
                                'Entrées',
                                formatCurrency(reg.totalInflows),
                                const Color(0xFF34D399),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _buildMiniStat(
                                'Sorties',
                                formatCurrency(reg.totalOutflows),
                                const Color(0xFFFBBF24),
                              ),
                            ),
                          ],
                        ),
                        if (reg.isClosed && difference != 0) ...[
                          const SizedBox(height: 10),
                          Text(
                            'Écart clôture : ${formatCurrency(difference)}',
                            style: const TextStyle(
                              color: Color(0xFFFCA5A5),
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'MOUVEMENTS RÉCENTS (${reg.transactions.length})',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (reg.transactions.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: isDark ? _slate900 : Colors.white,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Center(
                        child: Text(
                          'Aucun mouvement enregistré.',
                          style: TextStyle(color: Color(0xFF64748B)),
                        ),
                      ),
                    )
                  else
                    ...List.generate(reg.transactions.length, (index) {
                      final tx =
                          reg.transactions[reg.transactions.length - 1 - index];
                      final color = tx.isInflow ? _emerald600 : _crimson600;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: isDark ? _slate900 : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isDark
                                ? Colors.white10
                                : const Color(0xFFE2E8F0),
                          ),
                        ),
                        child: ListTile(
                          leading: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              _getIconForType(tx.type),
                              color: color,
                              size: 20,
                            ),
                          ),
                          title: Text(
                            tx.title,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: isDark ? Colors.white : _slate900,
                            ),
                          ),
                          subtitle: Text(
                            DateFormat('dd/MM HH:mm').format(tx.timestamp),
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF64748B),
                            ),
                          ),
                          trailing: Text(
                            '${tx.isInflow ? '+' : '-'} ${formatCurrency(tx.amount)}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13.5,
                              color: color,
                            ),
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: !reg.isClosed
          ? Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              decoration: BoxDecoration(
                color: isDark ? _slate900 : Colors.white,
                border: Border(
                  top: BorderSide(
                    color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _addInflow,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _emerald600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text(
                          'Entrée',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _addExpense,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _crimson600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.remove_rounded, size: 18),
                        label: const Text(
                          'Dépense',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _navigateToTransfer,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _indigo600,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                        label: const Text(
                          'Transfert',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildMiniStat(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: color,
              ),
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
        return Icons.shopping_bag_outlined;
      case 'delivery':
        return Icons.local_shipping_outlined;
      case 'expense':
        return Icons.money_off_rounded;
      case 'transfer_out':
        return Icons.arrow_outward_rounded;
      case 'transfer_in':
        return Icons.arrow_downward_rounded;
      default:
        return Icons.attach_money_rounded;
    }
  }
}
