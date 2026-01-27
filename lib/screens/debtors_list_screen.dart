import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../utils/formatters.dart';

class DebtorsListScreen extends StatefulWidget {
  const DebtorsListScreen({super.key});

  @override
  State<DebtorsListScreen> createState() => _DebtorsListScreenState();
}

class _DebtorsListScreenState extends State<DebtorsListScreen> {
  List<Map<String, dynamic>> _debtors = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _fetchDebtors();
  }

  Future<void> _fetchDebtors() async {
    try {
      // Fetch all customers and their orders to calculate debt
      // Note: In a larger app, this should be a stored procedure or a more efficient query
      final dynamic profilesResponse = await Supabase.instance.client
          .from('profiles')
          .select()
          .eq('role', 'customer');

      final dynamic ordersResponse = await Supabase.instance.client
          .from('orders')
          .select('customer_id, total_amount, paid_amount')
          .eq('status', 'delivered');

      final List profiles = profilesResponse as List;
      final List orders = ordersResponse as List;

      List<Map<String, dynamic>> debtorsList = [];

      for (var profile in profiles) {
        double totalDebt = 0;
        final customerOrders =
            orders.where((o) => o['customer_id'] == profile['id']);

        for (var order in customerOrders) {
          totalDebt += (order['total_amount'] as num).toDouble() -
              (order['paid_amount'] as num).toDouble();
        }

        if (totalDebt > 1) {
          // Show only if debt > 1 unit
          debtorsList.add({
            ...profile,
            'debt': totalDebt,
          });
        }
      }

      // Sort by debt amount descending
      debtorsList
          .sort((a, b) => (b['debt'] as double).compareTo(a['debt'] as double));

      setState(() {
        _debtors = debtorsList;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error fetching debtors: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final Uri launchUri = Uri(
      scheme: 'tel',
      path: phoneNumber,
    );
    if (await canLaunchUrl(launchUri)) {
      await launchUrl(launchUri);
    }
  }

  Future<void> _openWhatsApp(String phoneNumber) async {
    final String url = formatWhatsAppUrl(phoneNumber);
    final Uri whatsappUri = Uri.parse(url);
    
    debugPrint('Attempting to launch WhatsApp: $url');
    
    try {
      if (await canLaunchUrl(whatsappUri)) {
        await launchUrl(whatsappUri, mode: LaunchMode.externalApplication);
      } else {
        // Fallback for some devices or if the specific scheme fails check
        // We try launching it as a general web URL which commonly redirects to app
        await launchUrl(whatsappUri, mode: LaunchMode.externalNonBrowserApplication);
      }
    } catch (e) {
      debugPrint('Error launching WhatsApp: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
           SnackBar(content: Text('Could not open WhatsApp: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: BrandedAppBar(
        title: Text(l10n.debtorsList),
        showToggles: false,
      ),
      body: RefreshIndicator(
        onRefresh: _fetchDebtors,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _debtors.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.money_off,
                            size: 64, color: Colors.grey.shade400),
                        const SizedBox(height: 16),
                        Text(
                          l10n.noDebtorsFound,
                          style: TextStyle(
                              color: Colors.grey.shade600, fontSize: 16),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _debtors.length,
                    itemBuilder: (context, index) {
                      final debtor = _debtors[index];
                      return Card(
                        margin: const EdgeInsets.only(bottom: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        elevation: 2,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Text(
                                      debtor['name'],
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Colors.red.shade50,
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                          color: Colors.red.shade200),
                                    ),
                                    child: Text(
                                      formatCurrency(debtor['debt']),
                                      style: const TextStyle(
                                        color: Colors.red,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 16,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              if (debtor['address'] != null &&
                                  debtor['address'].isNotEmpty)
                                Row(
                                  children: [
                                    const Icon(Icons.location_on_outlined,
                                        size: 16, color: Colors.grey),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        debtor['address'],
                                        style: TextStyle(
                                            color: Colors.grey.shade700,
                                            fontSize: 14),
                                      ),
                                    ),
                                  ],
                                ),
                              const SizedBox(height: 16),
                              Row(
                                children: [
                                  if (debtor['phone'] != null &&
                                      debtor['phone'].isNotEmpty) ...[
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: () =>
                                            _makePhoneCall(debtor['phone']),
                                        icon: const Icon(Icons.phone, size: 18),
                                        label: Text(l10n.phone),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.blue,
                                          side: const BorderSide(
                                              color: Colors.blue),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: () =>
                                            _openWhatsApp(debtor['phone']),
                                        icon:
                                            const Icon(Icons.message, size: 18),
                                        label: const Text('WhatsApp'),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.green,
                                          side: const BorderSide(
                                              color: Colors.green),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}
