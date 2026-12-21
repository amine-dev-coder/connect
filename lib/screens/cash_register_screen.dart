import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../services/cash_register_service.dart';
import '../services/driver_permission_service.dart';
import '../services/expense_category_service.dart';
import '../models/expense_category.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';
import 'cash_counting_screen.dart';
import 'sync_status_screen.dart';
import 'transfer_cash_screen.dart';
import 'transfer_on_close_screen.dart';

class CashRegisterScreen extends StatefulWidget {
  const CashRegisterScreen({super.key});

  @override
  State<CashRegisterScreen> createState() => _CashRegisterScreenState();
}

class _CashRegisterScreenState extends State<CashRegisterScreen>
    with WidgetsBindingObserver {
  final _cashService = CashRegisterService();
  CashRegisterData? _register;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DriverPermissionService().revision.addListener(_onPermissionsChanged);
    _loadRegister();
  }

  void _onPermissionsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    DriverPermissionService().revision.removeListener(_onPermissionsChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Force refresh the UI state when the app is brought back to the foreground
      // to resolve the 8-10 hour background stagnation bug.
      _loadRegister();
    }
  }

  Future<void> _loadRegister({
    int retryCount = 0,
    bool allowAutoCreate = true,
  }) async {
    setState(() => _isLoading = true);
    try {
      var data = await _cashService.getActiveRegister();

      // Auto-open a fresh register only when allowed and no register was closed today.
      if (allowAutoCreate &&
          (data == null || (data.isClosed && !data.wasClosedToday))) {
        await _cashService.createNewRegister();
        data = await _cashService.getActiveRegister();

        // If it's still null, it means there's a serious visibility issue (likely RLS)
        if (data == null) {
          throw Exception(
            'Cannot see the cashbox. Check your phone date or RLS permissions.',
          );
        }
      }

      if (mounted) {
        setState(() {
          _register = data;
          _isLoading = false;
          _error = null;
        });
      }
    } catch (e) {
      debugPrint('Error loading register: $e');

      // Auto-retry logic for network interface handover (e.g., switching from 4G to Office Wi-Fi)
      final errorStr = e.toString();
      if (retryCount < 1 &&
          (errorStr.contains('SocketException') ||
              errorStr.contains('ClientException') ||
              errorStr.contains('HandshakeException'))) {
        debugPrint(
          'Network exception detected during load. Retrying in 2 seconds to allow network stack to stabilize...',
        );
        await Future.delayed(const Duration(seconds: 2));
        if (mounted) {
          return _loadRegister(retryCount: retryCount + 1);
        }
      }

      if (mounted) {
        setState(() {
          _error = errorStr.replaceAll('Exception: ', '');
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _addExpense() async {
    if (_register == null || _register!.isClosed) return;
    final l10n = AppLocalizations.of(context)!;
    final titleController = TextEditingController();
    final amountController = TextEditingController();

    try {
      // Fetch categories
      final categoryService = ExpenseCategoryService();
      final Future<List<ExpenseCategory>> categoriesFuture = categoryService
          .getActiveCategories();
      String? selectedCategoryId;

      final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) {
        return FutureBuilder<List<ExpenseCategory>>(
          future: categoriesFuture,
          builder: (context, snapshot) {
            return StatefulBuilder(
              builder: (context, setState) {
                return AlertDialog(
                  title: Text(l10n.addExpense),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (snapshot.connectionState == ConnectionState.waiting)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 16.0),
                            child: CircularProgressIndicator(),
                          )
                        else if (snapshot.hasError)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 16.0),
                            child: Text(
                              'Erreur lors du chargement des catégories',
                              style: TextStyle(color: Colors.red),
                              textAlign: TextAlign.center,
                            ),
                          )
                        else if (snapshot.hasData && snapshot.data!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12.0),
                            child: DropdownButtonFormField<String>(
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Catégorie *', // Required
                                border: OutlineInputBorder(),
                              ),
                              initialValue:
                                  selectedCategoryId ?? snapshot.data!.first.id,
                              items: snapshot.data!.map((c) {
                                return DropdownMenuItem(
                                  value: c.id,
                                  child: Text(
                                    c.name,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: (val) {
                                setState(() {
                                  selectedCategoryId = val;
                                });
                              },
                            ),
                          ),
                        TextField(
                          controller: titleController,
                          decoration: const InputDecoration(
                            labelText: 'Description (optionnel)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: amountController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: '${l10n.amountDzd} *', // Required
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(l10n.cancel),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        final finalCategoryId =
                            selectedCategoryId ??
                            (snapshot.hasData && snapshot.data!.isNotEmpty
                                ? snapshot.data!.first.id
                                : null);

                        if (finalCategoryId == null) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Veuillez sélectionner une catégorie',
                              ),
                            ),
                          );
                          return;
                        }
                        final amount = double.tryParse(amountController.text);
                        if (amount == null || amount <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Veuillez saisir un montant valide',
                              ),
                            ),
                          );
                          return;
                        }

                        if (amount > _register!.expectedBalance) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Solde insuffisant dans la caisse pour effectuer cette dépense.',
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                          return;
                        }

                        Navigator.pop(context, {
                          'title': titleController.text.trim(),
                          'amount': amount,
                          'categoryId': finalCategoryId,
                        });
                      },
                      child: Text(l10n.add),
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
        try {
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
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l10n.errorAddingExpense(e.toString()))),
            );
          }
        }
      }
    } finally {
      titleController.dispose();
      amountController.dispose();
    }
  }

  Future<void> _addInflow() async {
    if (_register == null || _register!.isClosed) return;
    final l10n = AppLocalizations.of(context)!;
    final titleController = TextEditingController();
    final amountController = TextEditingController();

    try {
      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.addMoney),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                decoration: InputDecoration(
                  labelText: l10n.entryReason,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amountController,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: l10n.amountDzd,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel),
            ),
            ElevatedButton(
              onPressed: () {
                final normalized = amountController.text
                    .trim()
                    .replaceAll(' ', '')
                    .replaceAll(',', '.');
                final amount = double.tryParse(normalized);
                if (amount != null &&
                    amount > 0 &&
                    titleController.text.trim().isNotEmpty) {
                  Navigator.pop(context, {
                    'title': titleController.text.trim(),
                    'amount': amount,
                  });
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Veuillez saisir un motif et un montant supérieur à 0.',
                      ),
                      backgroundColor: Colors.orange,
                    ),
                  );
                }
              },
              child: Text(l10n.add),
            ),
          ],
        ),
      );

      if (result != null) {
        try {
          await _cashService.addTransaction(
            _register!.id,
            result['title'],
            result['amount'],
            true,
            null, // This maps to type NULL in the DB thanks to forceNullType=true
            true, // forceNullType: true
            'money income', // Pass 'money income' as the category
          );
          await _loadRegister();
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('${l10n.error}: ${e.toString()}')),
            );
          }
        }
      }
    } finally {
      titleController.dispose();
      amountController.dispose();
    }
  }

  Future<void> _closeRegister() async {
    if (_register == null || _register!.isClosed) return;

    double liveExpected;
    try {
      liveExpected = await _cashService.getLiveRegisterBalance(_register!.id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Impossible de vérifier le solde en direct : $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (countingCtx) => CashCountingScreen(
          title: AppLocalizations.of(countingCtx)!.closingCashRegister,
          showExpectedBalance: true,
          expectedBalance: liveExpected,
          requireExactMatch: true,
          onConfirm: (total, counts, reason) async {
            // Step 2: Mandatory Transfer before actual closure
            if (!countingCtx.mounted) return;
            final closeSuccess = await Navigator.push(
              countingCtx,
              MaterialPageRoute(
                builder: (_) => TransferOnCloseScreen(
                  currentRegister: _register!,
                  actualBalance: total,
                  discrepancyReason: reason,
                ),
              ),
            );

            if (closeSuccess == true) {
              if (countingCtx.mounted) {
                Navigator.pop(countingCtx); // Back from counting screen
              }
              if (mounted) {
                _loadRegister(allowAutoCreate: false);
              }
            }
          },
        ),
      ),
    );
  }

  Future<void> _navigateToTransfer() async {
    if (_register == null || _register!.isClosed) return;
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
    final l10n = AppLocalizations.of(context)!;

    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_register == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.cashRegister)),
        body: Column(
          children: [
            OfflineBanner(isAdmin: false, onReconnect: _loadRegister),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.error_outline, size: 64, color: Colors.red),
                    const SizedBox(height: 16),
                    Text(
                      'Impossible de charger le coffre.\nFailed to load cashbox.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey[700]),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.red, fontSize: 12),
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    ElevatedButton.icon(
                      onPressed: _loadRegister,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Réessayer / Retry'),
                    ),
                    const SizedBox(height: 12),
                    TextButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const SyncStatusScreen(),
                        ),
                      ),
                      icon: const Icon(Icons.sync_problem),
                      label: const Text('Vérifier Sync / Check Sync'),
                    ),
                  ],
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
      appBar: AppBar(
        title: Text(l10n.cashRegister),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadRegister,
            tooltip: 'Actualiser / تحديث',
          ),
          IconButton(
            icon: const Icon(Icons.sync_problem),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => const SyncStatusScreen()),
            ),
          ),
        ],
      ),
      backgroundColor: Colors.grey[100],
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadRegister),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadRegister,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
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
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Text(
                      l10n.currentBalance,
                      style: TextStyle(color: Colors.grey[600]),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      DriverPermissionService().canViewCashBalance
                          ? formatCurrency(reg.expectedBalance)
                          : '•••••• DA',
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).primaryColor,
                      ),
                    ),
                    if (!DriverPermissionService().canViewCashBalance)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          'Solde caisse masqué par l\'administrateur',
                          style: TextStyle(
                            color: Colors.grey,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    if (reg.isClosed &&
                        DriverPermissionService().canViewCashBalance) ...[
                      const Divider(height: 32),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            l10n.actualCash,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            formatCurrency(reg.actualClosingBalance ?? 0),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      if (difference != 0) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              l10n.difference,
                              style: const TextStyle(color: Colors.red),
                            ),
                            Text(
                              formatCurrency(difference),
                              style: const TextStyle(
                                color: Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        if (reg.discrepancyReason != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            l10n.reasonLabel(reg.discrepancyReason!),
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ],
                    if (reg.isClosed) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red[50],
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          l10n.registerClosed,
                          style: const TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Breakdown (hidden if balance visibility revoked)
              if (DriverPermissionService().canViewCashBalance)
                Row(
                  children: [
                    Expanded(
                      child: _buildMiniCard(
                        l10n.inflow,
                        reg.totalInflows,
                        Colors.green[50]!,
                        Colors.green,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _buildMiniCard(
                        l10n.outflow,
                        reg.totalOutflows,
                        Colors.orange[50]!,
                        Colors.orange,
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 24),

              // Transactions List
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  l10n.transactions,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey[800],
                  ),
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
                      side: BorderSide(color: Colors.grey.shade200),
                    ),
                    child: ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: tx.isInflow
                              ? Colors.green.withValues(alpha: 0.1)
                              : Colors.red.withValues(alpha: 0.1),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _getIconForType(tx.type),
                          color: tx.isInflow ? Colors.green : Colors.red,
                          size: 20,
                        ),
                      ),
                      title: Text(
                        tx.title,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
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
      ),
    ),
  ],
),
      floatingActionButton: null,
      bottomNavigationBar: !reg.isClosed
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Builder(
                      builder: (context) {
                        final perms = DriverPermissionService();
                        final canManual = perms.hasPermission(
                          DriverPermissionKeys.cashManualEntry,
                        );
                        final canTransfer = perms.hasPermission(
                          DriverPermissionKeys.cashTransfer,
                        );
                        final actionButtons = <Widget>[
                          if (canManual)
                            Expanded(
                              child: ElevatedButton(
                                onPressed: _addInflow,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.green,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 4,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  elevation: 2,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.add_circle_outline,
                                      size: 24,
                                    ),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        l10n.addMoney,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (canManual)
                            Expanded(
                              child: ElevatedButton(
                                onPressed: _addExpense,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.orange,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 4,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  elevation: 2,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.remove_circle_outline,
                                      size: 24,
                                    ),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        l10n.addExpense,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (canTransfer)
                            Expanded(
                              child: ElevatedButton(
                                onPressed: _navigateToTransfer,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.blue,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                    horizontal: 4,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  elevation: 2,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.swap_horiz, size: 24),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        l10n.transferBtn,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ];
                        if (actionButtons.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                for (int i = 0; i < actionButtons.length; i++) ...[
                                  if (i > 0) const SizedBox(width: 8),
                                  actionButtons[i],
                                ],
                              ],
                            ),
                            const SizedBox(height: 16),
                          ],
                        );
                      },
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _closeRegister,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.black,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          l10n.closeRegisterLong,
                          style: const TextStyle(fontWeight: FontWeight.bold),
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

  Widget _buildMiniCard(
    String label,
    double value,
    Color bgColor,
    Color textColor,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: textColor.withValues(alpha: 0.8),
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value.toStringAsFixed(0),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: textColor,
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
        return Icons.shopping_bag;
      case 'delivery':
        return Icons.local_shipping;
      case 'expense':
        return Icons.money_off;
      case 'transfer_out':
        return Icons.arrow_outward;
      case 'transfer_in':
        return Icons.arrow_downward;
      default:
        return Icons.attach_money;
    }
  }
}
