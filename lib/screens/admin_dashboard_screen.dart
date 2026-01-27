import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import '../utils/constants.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../widgets/app_drawer.dart';
import 'package:provider/provider.dart';
import '../providers/theme_provider.dart';
import '../providers/locale_provider.dart';
import '../services/admin_service.dart';
import '../services/profile_service.dart';
import '../utils/formatters.dart';
import 'admin_cash_archive_screen.dart';
import '../services/cash_register_service.dart';

class AdminDashboardScreen extends StatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends State<AdminDashboardScreen> {
  int _selectedIndex = 0;
  bool _isLoading = true;
  Map<String, dynamic> _stats = {
    'totalSalesToday': 0.0,
    'activeDrivers': 0,
    'pendingOrders': 0,
    'totalDebt': 0.0,
  };

  final _adminService = AdminService();

  @override
  void initState() {
    super.initState();
    _fetchDashboardData();
  }

  Future<void> _fetchDashboardData() async {
    setState(() => _isLoading = true);
    try {
      final stats = await _adminService.getDashboardStats();
      if (mounted) {
        setState(() {
          _stats = stats;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching admin dashboard data: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    // Define tabs content based on selection
    Widget content;
    switch (_selectedIndex) {
      case 0:
        content = _buildOverviewTab(l10n);
        break;
      case 1:
        content = _buildOrdersTab(l10n);
        break;
      case 2:
        content = _buildCustomersTab(l10n);
        break;
      case 3:
        content = _buildDriversTab(l10n);
        break;
      case 4:
        content = _buildProductsTab(l10n);
        break;
      default:
        content = _buildOverviewTab(l10n);
    }

    return Scaffold(
      appBar: BrandedAppBar(
        showDrawer: true,
        title:
            Text(l10n.adminDashboard), // Ensure this key exists or use a string
      ),
      drawer: AppDrawer(
        // Keep existing drawer callbacks
        onPersonalInfoTap: () {},
        onLanguageTap: () {},
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : content,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: _onItemTapped,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.list_alt),
            label: 'Orders',
          ),
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people),
            label: 'Customers',
          ),
          NavigationDestination(
            icon: Icon(Icons.drive_eta_outlined),
            selectedIcon: Icon(Icons.drive_eta),
            label: 'Drivers',
          ),
          NavigationDestination(
            icon: Icon(Icons.inventory_2_outlined),
            selectedIcon: Icon(Icons.inventory_2),
            label: 'Products',
          ),
        ],
      ),
    );
  }

  Widget _buildOverviewTab(AppLocalizations l10n) {
    return RefreshIndicator(
      onRefresh: _fetchDashboardData,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        physics: const AlwaysScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Today's Overview",
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 16),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisSpacing: 16,
              mainAxisSpacing: 16,
              childAspectRatio: 1.3,
              children: [
                _buildStatCard(
                  title: "Total Sales",
                  value: formatCurrency(_stats['totalSalesToday']),
                  icon: Icons.attach_money,
                  color: Colors.green,
                ),
                _buildStatCard(
                  title: "Pending Orders",
                  value: _stats['pendingOrders'].toString(),
                  icon: Icons.pending_actions,
                  color: Colors.orange,
                ),
                _buildStatCard(
                  title: "Total Debt",
                  value: formatCurrency(_stats['totalDebt']),
                  icon: Icons.money_off,
                  color: Colors.red,
                ),
                _buildStatCard(
                  title: "Active Drivers",
                  value: _stats['activeDrivers'].toString(),
                  icon: Icons.people,
                  color: Colors.blue,
                ),
                GestureDetector(
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const AdminCashArchiveScreen())),
                  child: _buildStatCard(
                    title: "Cash Archives",
                    value: "View All",
                    icon: Icons.history,
                    color: Colors.purple,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  "Today's Registers",
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _selectedIndex = 3), // Go to drivers tab
                  child: const Text('View All Drivers'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FutureBuilder<List<CashRegisterData>>(
              future: CashRegisterService().getAllRegisters(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting)
                  return const Center(child: CircularProgressIndicator());

                final todayRegs = (snapshot.data ?? []).where((r) {
                  final now = DateTime.now();
                  return r.date.year == now.year &&
                      r.date.month == now.month &&
                      r.date.day == now.day;
                }).toList();

                if (todayRegs.isEmpty) {
                  return Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(12)),
                    child: const Text('No registers initialized today.',
                        style: TextStyle(
                            color: Colors.grey, fontStyle: FontStyle.italic)),
                  );
                }

                return ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: todayRegs.length,
                  itemBuilder: (context, index) {
                    final reg = todayRegs[index];
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: Colors.grey.shade200)),
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: Colors.blue.shade50,
                          child: const Icon(Icons.person,
                              color: Colors.blue, size: 20),
                        ),
                        title: Text(reg.driverName ?? 'Unknown Driver',
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(
                            reg.isClosed ? 'Status: Closed' : 'Status: Open',
                            style: TextStyle(
                                color:
                                    reg.isClosed ? Colors.red : Colors.green)),
                        trailing: reg.isClosed
                            ? TextButton.icon(
                                onPressed: () => _showReopenConfirmation(reg),
                                icon: const Icon(Icons.lock_open, size: 16),
                                label: const Text('REOPEN'),
                                style: TextButton.styleFrom(
                                    foregroundColor: Colors.orange),
                              )
                            : const Icon(Icons.check_circle,
                                color: Colors.green, size: 20),
                      ),
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showReopenConfirmation(CashRegisterData reg) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Reopen ${reg.driverName}\'s register?'),
        content: const Text(
            'This will allow the driver to modify today\'s transactions again.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('CANCEL')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            child: const Text('REOPEN'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await CashRegisterService().reopenRegister(reg.id);
      setState(() {}); // Refresh
    }
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Icon(icon, color: color, size: 32),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCustomersTab(AppLocalizations l10n) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _adminService.getAllCustomersWithDebt(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}'));
        }
        final customers = snapshot.data ?? [];
        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: customers.length,
          itemBuilder: (context, index) {
            final customer = customers[index];
            final debt = customer['debt'] as double? ?? 0.0;
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor:
                      Theme.of(context).primaryColor.withOpacity(0.1),
                  child: Text(customer['name'].isNotEmpty
                      ? customer['name'][0].toUpperCase()
                      : '?'),
                ),
                title: Text(customer['name']),
                subtitle: Text(customer['phone'] ?? 'No Phone'),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(l10n.debt, style: const TextStyle(fontSize: 10)),
                    Text(
                      formatCurrency(debt),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: debt > 0 ? Colors.red : Colors.green,
                      ),
                    ),
                  ],
                ),
                onTap: () {
                  // TODO: Naviagte to customer details
                },
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDriversTab(AppLocalizations l10n) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _adminService.getAllDrivers(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final drivers = snapshot.data ?? [];
        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: drivers.length,
          itemBuilder: (context, index) {
            final driver = drivers[index];
            return Card(
              child: ListTile(
                leading: const Icon(Icons.drive_eta),
                title: Text(driver['name']),
                subtitle: Text(driver['phone'] ?? ''),
                trailing:
                    const Chip(label: Text('Active')), // TODO: Real status
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildOrdersTab(AppLocalizations l10n) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _adminService.getAllOrders(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}'));
        }
        final orders = snapshot.data ?? [];
        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: orders.length,
          itemBuilder: (context, index) {
            final order = orders[index];
            final customer = order['customer'] as Map<String, dynamic>?;
            final driver = order['driver'] as Map<String, dynamic>?;

            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                title: Text(
                    '${l10n.orderId}: #${order['id'].toString().substring(0, 5)}'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${l10n.fullName}: ${customer?['name'] ?? ''}'),
                    Row(
                      children: [
                        Text('${l10n.status}: '),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: order['status'] == 'pending'
                                ? Colors.orange.withOpacity(0.2)
                                : order['status'] == 'delivered'
                                    ? Colors.green.withOpacity(0.2)
                                    : Colors.grey.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            order['status'],
                            style: TextStyle(
                              fontSize: 12,
                              color: order['status'] == 'pending'
                                  ? Colors.orange.shade800
                                  : order['status'] == 'delivered'
                                      ? Colors.green.shade800
                                      : Colors.grey.shade800,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (driver != null)
                      Text(
                          '${l10n.driverDashboard.split(' ')[1]}: ${driver['name']}'),
                  ],
                ),
                trailing: Text('${order['total_amount']} ${l10n.currency}'),
                onTap: () {
                  // TODO: Order details / Assign driver
                },
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildProductsTab(AppLocalizations l10n) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _adminService.getAllProducts(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}'));
        }
        final products = snapshot.data ?? [];
        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: products.length,
          itemBuilder: (context, index) {
            final product = products[index];
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                leading: Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: Colors.grey.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                    image: product['image_url'] != null
                        ? DecorationImage(
                            image: NetworkImage(product['image_url']),
                            fit: BoxFit.cover)
                        : null,
                  ),
                  child: product['image_url'] == null
                      ? const Icon(Icons.inventory_2)
                      : null,
                ),
                title: Text(product['name']),
                subtitle: Text(
                    '${product['price_per_unit']} ${l10n.currency} / Unit'),
                trailing: PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'edit') {
                      // TODO: Navigate to Edit Product
                    } else if (value == 'delete') {
                      _deleteProduct(product['id']);
                    }
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'edit',
                      child: Row(
                        children: [
                          Icon(Icons.edit),
                          SizedBox(width: 8),
                          Text('Edit')
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete, color: Colors.red),
                          SizedBox(width: 8),
                          Text('Delete', style: TextStyle(color: Colors.red))
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _deleteProduct(dynamic productId) async {
    // Basic delete confirmation
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Product'),
        content: const Text('Are you sure you want to delete this product?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );

    if (confirm == true) {
      setState(() => _isLoading = true);
      try {
        await Supabase.instance.client
            .from(AppConstants.tableProducts)
            .delete()
            .eq('id', productId);
        setState(() {}); // Refresh
      } catch (e) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Error: $e')));
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    }
  }
}
