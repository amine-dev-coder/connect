import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../utils/formatters.dart';

class DriverArchiveScreen extends StatefulWidget {
  const DriverArchiveScreen({super.key});

  @override
  State<DriverArchiveScreen> createState() => _DriverArchiveScreenState();
}

class _DriverArchiveScreenState extends State<DriverArchiveScreen> {
  List<Map<String, dynamic>> _archivedOrders = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _fetchArchive();
  }

  Future<void> _fetchArchive() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;

    try {
      final dynamic response = await Supabase.instance.client
          .from('orders')
          .select('*, customer:customer_id(name, phone, address)')
          .eq('delivered_by', user.id)
          .eq('status', 'delivered')
          .order('delivered_at', ascending: false);

      setState(() {
        _archivedOrders = List<Map<String, dynamic>>.from(response as List);
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error fetching archive: $e');
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: BrandedAppBar(
        title: Text(l10n.deliveryArchive),
        showToggles: false,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _archivedOrders.isEmpty
              ? Center(child: Text(l10n.noArchivedDeliveries))
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: _archivedOrders.length,
                  itemBuilder: (context, index) {
                    final order = _archivedOrders[index];
                    final customer = order['customer'] as Map<String, dynamic>?;

                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: ListTile(
                        title: Text(
                            '#${order['id'].toString().substring(0, 5)} - ${customer?['name'] ?? 'Unknown'}'),
                        subtitle: Text(
                          l10n.deliveredOn(
                            order['delivered_at'] != null
                                ? '${order['delivered_at'].toString().split('T')[0]} ${order['delivered_at'].toString().split('T')[1].substring(0, 5)}'
                                : '',
                          ),
                        ),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              formatCurrency(
                                  (order['paid_amount'] as num).toDouble()),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.green,
                              ),
                            ),
                            Text(l10n.collected,
                                style: const TextStyle(fontSize: 10)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
