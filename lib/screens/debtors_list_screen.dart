import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../l10n/app_localizations.dart';
import '../widgets/branded_app_bar.dart';
import '../utils/formatters.dart';
import 'all_orders_screen.dart';

class DebtorsListScreen extends StatefulWidget {
  const DebtorsListScreen({super.key});

  @override
  State<DebtorsListScreen> createState() => _DebtorsListScreenState();
}

class _DebtorsListScreenState extends State<DebtorsListScreen> {
  List<Map<String, dynamic>> _allCustomers = [];
  List<Map<String, dynamic>> _filteredCustomers = [];
  bool _isLoading = true;
  bool _showOnlyDebtors = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _fetchDebtors();
  }

  Future<void> _fetchDebtors() async {
    try {
      // Fetch customers and use the atomic total_debt column
      final dynamic profilesResponse = await Supabase.instance.client
          .from('profiles')
          .select()
          .eq('role', 'customer')
          .order('total_debt', ascending: false);

      final List profiles = profilesResponse as List;
      List<Map<String, dynamic>> debtorsList = [];

      for (var profile in profiles) {
        final double debt = (profile['total_debt'] as num? ?? 0).toDouble();
        debtorsList.add({...profile, 'debt': debt});
      }

      setState(() {
        _allCustomers = debtorsList;
        _isLoading = false;
        _applyFilters();
      });
    } catch (e) {
      debugPrint('Error fetching debtors: $e');
      setState(() => _isLoading = false);
    }
  }

  void _applyFilters() {
    final query = _searchController.text.toLowerCase();
    setState(() {
      _filteredCustomers = _allCustomers.where((customer) {
        final matchesSearch = customer['name']
            .toString()
            .toLowerCase()
            .contains(query);
        final matchesDebtorFilter =
            !_showOnlyDebtors || (customer['debt'] as double) > 0;
        return matchesSearch && matchesDebtorFilter;
      }).toList();

      // Sort: Debtors first (highest debt), then alphabetically
      _filteredCustomers.sort((a, b) {
        final debtA = a['debt'] as double;
        final debtB = b['debt'] as double;
        if (debtA != debtB) return debtB.compareTo(debtA);
        return a['name'].toString().compareTo(b['name'].toString());
      });
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final Uri launchUri = Uri(scheme: 'tel', path: phoneNumber);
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
        await launchUrl(
          whatsappUri,
          mode: LaunchMode.externalNonBrowserApplication,
        );
      }
    } catch (e) {
      debugPrint('Error launching WhatsApp: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context)!.whatsappError(e)),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: BrandedAppBar(title: Text(l10n.debtorsList), showToggles: false),
      body: Column(
        children: [
          // Filter & Search Header
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                TextField(
                  controller: _searchController,
                  onChanged: (_) => _applyFilters(),
                  decoration: InputDecoration(
                    hintText: l10n.searchCustomerDebt,
                    prefixIcon: const Icon(Icons.search),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 0),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    FilterChip(
                      label: Text(l10n.customersList),
                      selected: !_showOnlyDebtors,
                      onSelected: (val) {
                        setState(() {
                          _showOnlyDebtors = false;
                          _applyFilters();
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    FilterChip(
                      label: Text(l10n.debtorsList),
                      selected: _showOnlyDebtors,
                      onSelected: (val) {
                        setState(() {
                          _showOnlyDebtors = true;
                          _applyFilters();
                        });
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _fetchDebtors,
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _filteredCustomers.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.people_outline,
                            size: 64,
                            color: Colors.grey.shade400,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            l10n.noDebtorsFound,
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _filteredCustomers.length,
                      itemBuilder: (context, index) {
                        final debtor = _filteredCustomers[index];
                        return InkWell(
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => AllOrdersScreen(
                                  customerId: debtor['id'],
                                  customerName: debtor['name'],
                                ),
                              ),
                            );
                          },
                          child: Card(
                            margin: const EdgeInsets.only(bottom: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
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
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.red.shade50,
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                          border: Border.all(
                                            color: Colors.red.shade200,
                                          ),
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
                                        const Icon(
                                          Icons.location_on_outlined,
                                          size: 16,
                                          color: Colors.grey,
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            debtor['address'],
                                            style: TextStyle(
                                              color: Colors.grey.shade700,
                                              fontSize: 14,
                                            ),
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
                                            icon: const Icon(
                                              Icons.phone,
                                              size: 18,
                                            ),
                                            label: Text(l10n.phone),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: Colors.blue,
                                              side: const BorderSide(
                                                color: Colors.blue,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: () =>
                                                _openWhatsApp(debtor['phone']),
                                            icon: const Icon(
                                              Icons.message,
                                              size: 18,
                                            ),
                                            label: const Text('WhatsApp'),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: Colors.green,
                                              side: const BorderSide(
                                                color: Colors.green,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
