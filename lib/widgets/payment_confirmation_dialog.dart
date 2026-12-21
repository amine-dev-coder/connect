import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import '../models/profile.dart';
import '../models/enums.dart';
import '../models/wilaya.dart';
import '../models/commune.dart';
import '../services/profile_service.dart';
import '../services/order_service.dart';
import '../services/location_service.dart';
import '../services/driver_permission_service.dart';

class PaymentConfirmationDialog extends StatefulWidget {
  final double totalAmount;
  final bool isDirectSale;
  final String? initialName;
  final String? initialPhone;
  final String? initialCustomerId;
  final bool isPreOrder;
  final DateTime? sourcePreOrderValidUntil;

  const PaymentConfirmationDialog({
    super.key,
    required this.totalAmount,
    this.isDirectSale = false,
    this.initialName,
    this.initialPhone,
    this.initialCustomerId,
    this.isPreOrder = false,
    this.sourcePreOrderValidUntil,
  });

  @override
  State<PaymentConfirmationDialog> createState() =>
      _PaymentConfirmationDialogState();
}

class _PaymentConfirmationDialogState extends State<PaymentConfirmationDialog> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _discountController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();

  String? _selectedCustomerId;
  double? _selectedCustomerDebt;
  String? _selectedCustomerAddress;
  double _discount = 0;
  double _paid = 0;

  List<Wilaya> _wilayas = [];
  List<Commune> _communes = [];
  Wilaya? _selectedWilaya;
  Commune? _selectedCommune;

  // New Architecture State
  bool _isCreatingNewClient = false;
  bool _isSavingClient = false;
  bool _isSearching = false;
  List<Profile> _searchResults = [];
  Profile? _lockedClient;
  final FocusNode _searchFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.initialName ?? '';
    _phoneController.text = widget.initialPhone ?? '';
    _selectedCustomerId = widget.initialCustomerId;
    _paid = widget.totalAmount; // Default to paid in full
    _amountController.text = widget.totalAmount.toStringAsFixed(0);
    
    if (_selectedCustomerId != null && _selectedCustomerId!.isNotEmpty) {
      _fetchCustomerDetails(_selectedCustomerId!);
    }
    _loadWilayas();
  }

  Future<void> _loadWilayas() async {
    final locationService = LocationService();
    final wilayas = await locationService.getWilayas();
    if (mounted) {
      setState(() {
        _wilayas = wilayas;
      });
    }
  }

  Future<void> _loadCommunes(int wilayaId) async {
    final locationService = LocationService();
    final communes = await locationService.getCommunes(wilayaId);
    if (mounted) {
      setState(() {
        _communes = communes;
        _selectedCommune = null;
      });
    }
  }

  Future<void> _fetchCustomerDetails(String customerId) async {
    try {
      // 1. Fetch real-time debt bypassing the 5min cache
      final debt = await OrderService().getDebt(customerId);
      if (mounted) {
        setState(() {
          _selectedCustomerDebt = debt;
        });
      }

      // 2. Fetch full profile to ensure we have the address (fallback to offline)
      Profile? fetchedProfile = await ProfileService().getProfile(customerId);
      fetchedProfile ??= await ProfileService().getProfileOffline(customerId);
      
      final profile = fetchedProfile;
      if (profile != null && mounted) {
        setState(() {
          _selectedCustomerAddress = profile.address;
          if (_nameController.text.isEmpty) _nameController.text = profile.name;
          if (_phoneController.text.isEmpty) _phoneController.text = profile.phone ?? '';
          
          if (profile.wilayaId != null && _wilayas.isNotEmpty) {
            _selectedWilaya = _wilayas.firstWhere((w) => w.id == profile.wilayaId, orElse: () => _wilayas.first);
            _loadCommunes(profile.wilayaId!).then((_) {
              if (mounted && profile.communeId != null && _communes.isNotEmpty) {
                setState(() {
                  _selectedCommune = _communes.firstWhere((c) => c.id == profile.communeId, orElse: () => _communes.first);
                });
              }
            });
          }

          // Mettre à jour le montant payé par défaut avec la dette incluse
          if (!widget.isPreOrder) {
            final newNetPayable = widget.totalAmount + _selectedCustomerDebt! - _discount;
            _paid = newNetPayable;
            _amountController.text = newNetPayable.toStringAsFixed(0);
          }
          
          _lockedClient = profile;
          _isCreatingNewClient = false;
        });
      }
    } catch (e) {
      debugPrint('Error fetching realtime customer details: $e');
    }
  }

  Future<void> _handleSearch(String query) async {
    if (query.isEmpty) {
      setState(() {
        _searchResults = [];
        _isSearching = false;
      });
      return;
    }

    setState(() => _isSearching = true);
    final results = await ProfileService().searchProfiles(query, role: UserRole.customer);
    if (mounted) {
      setState(() {
        _searchResults = results;
        _isSearching = false;
      });
    }
  }

  Future<void> _saveNewClient() async {
    if (_nameController.text.trim().isEmpty) return;
    setState(() => _isSavingClient = true);

    try {
      final customerId = await ProfileService().getOrCreateCustomer(
        name: _nameController.text.trim(),
        phone: _phoneController.text.trim(),
        address: _selectedCustomerAddress ?? '',
        wilayaId: _selectedWilaya?.id,
        communeId: _selectedCommune?.id,
      );
      
      setState(() {
        _selectedCustomerId = customerId;
        _selectedCustomerDebt = 0.0;
      });
      await _fetchCustomerDetails(customerId);
    } catch (e) {
      debugPrint('Failed to save client: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Erreur lors de la création du client'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSavingClient = false);
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _discountController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // Add current debt to the net payable amount
    final double currentDebt = !widget.isPreOrder ? (_selectedCustomerDebt ?? 0) : 0;
    final double netPayable = widget.totalAmount + currentDebt - _discount;

    return AlertDialog(
      title: Text(
        widget.isPreOrder 
            ? 'Sélectionner le Client' 
            : (widget.isDirectSale ? l10n.completeSale : l10n.confirmDelivery),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Warning if converting expired preorder
            if (widget.sourcePreOrderValidUntil != null && widget.sourcePreOrderValidUntil!.isBefore(DateTime.now())) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.shade300),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.orange.shade800),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Attention : Ce document a expiré le ${widget.sourcePreOrderValidUntil!.toLocal().toString().substring(0, 10)}. Vous pouvez tout de même le convertir en vente.',
                        style: TextStyle(color: Colors.orange.shade900, fontSize: 13, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (widget.isDirectSale || widget.isPreOrder) ...[
              if (_lockedClient != null) ...[
                // --- SELECTED CLIENT SUMMARY CARD ---
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primaryContainer
                        .withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              _lockedClient!.name,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.blue),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey),
                            onPressed: () {
                              setState(() {
                                _lockedClient = null;
                                _selectedCustomerId = null;
                                _selectedCustomerDebt = 0;
                                _nameController.clear();
                                _phoneController.clear();
                                _addressController.clear();
                                _selectedCustomerAddress = null;
                                _selectedWilaya = null;
                                _selectedCommune = null;
                                if (!widget.isPreOrder) {
                                  final newNetPayable = widget.totalAmount - _discount;
                                  _paid = newNetPayable;
                                  _amountController.text = newNetPayable.toStringAsFixed(0);
                                }
                              });
                            },
                          ),
                        ],
                      ),
                      if (_lockedClient!.phone != null && _lockedClient!.phone!.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.phone, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
                              const SizedBox(width: 8),
                              Text(_lockedClient!.phone!, style: TextStyle(color: Theme.of(context).colorScheme.onSurface)),
                            ],
                          ),
                        ),
                      if (_lockedClient!.address != null && _lockedClient!.address!.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            children: [
                              Icon(Icons.location_on, size: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
                              const SizedBox(width: 8),
                              Expanded(child: Text(_lockedClient!.address!, style: TextStyle(color: Theme.of(context).colorScheme.onSurface))),
                            ],
                          ),
                        ),
                      if (!widget.isPreOrder && _selectedCustomerDebt != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: [
                              Text('Dette actuelle:', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13)),
                              const SizedBox(width: 8),
                              Text(formatCurrency(_selectedCustomerDebt!), style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ] else if (_isCreatingNewClient) ...[
                // --- NEW CLIENT CREATION FORM ---
                Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Nouveau Client',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.grey),
                            onPressed: () {
                              setState(() {
                                _isCreatingNewClient = false;
                                _nameController.clear();
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _nameController,
                        decoration: InputDecoration(
                          labelText: l10n.name,
                          prefixIcon: const Icon(Icons.person_outline),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _phoneController,
                        keyboardType: TextInputType.phone,
                        decoration: InputDecoration(
                          labelText: l10n.phone,
                          prefixIcon: const Icon(Icons.phone_outlined),
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<Wilaya>(
                              decoration: const InputDecoration(
                                labelText: 'Wilaya',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              ),
                              isExpanded: true,
                              initialValue: _selectedWilaya,
                              items: _wilayas.map((Wilaya wilaya) {
                                return DropdownMenuItem<Wilaya>(
                                  value: wilaya,
                                  child: Text(wilaya.nameLatin, overflow: TextOverflow.ellipsis),
                                );
                              }).toList(),
                              onChanged: (Wilaya? newValue) {
                                setState(() {
                                  _selectedWilaya = newValue;
                                });
                                if (newValue != null) {
                                  _loadCommunes(newValue.id);
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<Commune>(
                              decoration: const InputDecoration(
                                labelText: 'Commune',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              ),
                              isExpanded: true,
                              initialValue: _selectedCommune,
                              items: _communes.map((Commune commune) {
                                return DropdownMenuItem<Commune>(
                                  value: commune,
                                  child: Text(commune.nameLatin, overflow: TextOverflow.ellipsis),
                                );
                              }).toList(),
                              onChanged: (Commune? newValue) {
                                setState(() {
                                  _selectedCommune = newValue;
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _addressController,
                        onChanged: (val) => _selectedCustomerAddress = val,
                        decoration: const InputDecoration(
                          labelText: 'Adresse détaillée',
                          prefixIcon: Icon(Icons.location_on_outlined),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 45,
                        child: ElevatedButton.icon(
                          onPressed: _isSavingClient ? null : _saveNewClient,
                          icon: _isSavingClient ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.save),
                          label: Text(_isSavingClient ? 'Enregistrement...' : 'Enregistrer le client'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.green,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                // --- SEARCH BAR ---
                const Text(
                  'Rechercher ou Ajouter un Client',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 8),
                TextField(
                  focusNode: _searchFocusNode,
                  controller: _nameController,
                  onChanged: _handleSearch,
                  decoration: InputDecoration(
                    hintText: 'Nom ou téléphone...',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _nameController.text.isNotEmpty 
                        ? IconButton(
                            icon: const Icon(Icons.clear), 
                            onPressed: () {
                              _nameController.clear();
                              _handleSearch('');
                            }
                          ) 
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
                if (_nameController.text.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Container(
                    constraints: const BoxConstraints(maxHeight: 250),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, 4))],
                    ),
                    child: _isSearching
                        ? const Padding(padding: EdgeInsets.all(16.0), child: Center(child: CircularProgressIndicator()))
                        : SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                              ..._searchResults.map((profile) => ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                                  child: Icon(Icons.person, color: Theme.of(context).colorScheme.primary),
                                ),
                                title: Text(profile.name),
                                subtitle: Text(profile.phone ?? 'Aucun téléphone'),
                                trailing: widget.isPreOrder ? null : Text(
                                  formatCurrency(profile.totalDebt),
                                  style: const TextStyle(
                                    color: Colors.red,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                onTap: () {
                                  _nameController.text = profile.name;
                                  _searchFocusNode.unfocus();
                                  _phoneController.text = profile.phone ?? '';
                                  _addressController.text = profile.address ?? '';
                                  _selectedCustomerId = profile.id;
                                  _selectedCustomerDebt = profile.totalDebt;
                                  _selectedCustomerAddress = profile.address;
                                  
                                  if (!widget.isPreOrder) {
                                    final newNetPayable = widget.totalAmount + _selectedCustomerDebt! - _discount;
                                    _paid = newNetPayable;
                                    _amountController.text = newNetPayable.toStringAsFixed(0);
                                  }
                                  
                                  setState(() {
                                    _lockedClient = profile;
                                    _isCreatingNewClient = false;
                                  });
                                  
                                  _fetchCustomerDetails(profile.id);
                                },
                              )),
                              if (DriverPermissionService().hasPermission(
                                DriverPermissionKeys.customersManage,
                              )) ...[
                                const Divider(height: 1),
                                ListTile(
                                  leading: const CircleAvatar(
                                    backgroundColor: Colors.green,
                                    child: Icon(Icons.add, color: Colors.white),
                                  ),
                                  title: Text(
                                    'Créer le client "${_nameController.text}"',
                                    style: const TextStyle(
                                      color: Colors.green,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  onTap: () {
                                    _searchFocusNode.unfocus();
                                    setState(() {
                                      _isCreatingNewClient = true;
                                    });
                                  },
                                ),
                              ],
                              ],
                            ),
                          ),
                  ),
                ],
              ],

              const Divider(height: 32),
            ],
            
            if (!widget.isPreOrder) ...[
              // --- DECOMPOSITION DES MONTANTS ---
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Total (nouvelle facture) :',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                        ),
                        Text(formatCurrency(widget.totalAmount), style: const TextStyle(fontWeight: FontWeight.bold)),
                      ],
                    ),
                    if (_selectedCustomerDebt != null && _selectedCustomerDebt! > 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Expanded(child: Text('Dette actuelle (ancien solde) :', style: TextStyle(color: Colors.red))),
                          Text(formatCurrency(_selectedCustomerDebt!), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
                        ],
                      ),
                    ],
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8.0),
                      child: Divider(height: 1),
                    ),
                    Row(
                      children: [
                        Expanded(child: Text(l10n.netToPay, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                        Text(formatCurrency(netPayable), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blue, fontSize: 18)),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              
              if (DriverPermissionService().hasPermission(
                DriverPermissionKeys.salesCustomDiscount,
              )) ...[
                TextField(
                  controller: _discountController,
                  decoration: InputDecoration(
                    labelText: l10n.discountAmount,
                    prefixIcon: const Icon(Icons.discount_outlined),
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  ),
                  keyboardType: TextInputType.number,
                  onChanged: (value) {
                    setState(() {
                      final parsed = double.tryParse(value) ?? 0;
                      _discount = parsed.clamp(0.0, widget.totalAmount);
                      final updatedNetPayable =
                          widget.totalAmount +
                          (_selectedCustomerDebt ?? 0) -
                          _discount;
                      _paid = updatedNetPayable;
                      _amountController.text =
                          updatedNetPayable.toStringAsFixed(0);
                    });
                  },
                ),
                const SizedBox(height: 16),
              ],

              // Fast Options
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        if (_isCreatingNewClient) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Veuillez enregistrer le client d\'abord.')));
                          return;
                        }
                        Navigator.pop(context, {
                          'paid': netPayable,
                          'discount': _discount,
                          'name': _nameController.text,
                          'phone': _phoneController.text,
                          'customerId': _selectedCustomerId,
                          'wilayaId': _selectedWilaya?.id,
                          'communeId': _selectedCommune?.id,
                        });
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.green,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(l10n.paidInFull, style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        if (_isCreatingNewClient) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Veuillez enregistrer le client d\'abord.')));
                          return;
                        }
                        Navigator.pop(context, {
                          'paid': 0.0,
                          'discount': _discount,
                          'name': _nameController.text,
                          'phone': _phoneController.text,
                          'customerId': _selectedCustomerId,
                          'wilayaId': _selectedWilaya?.id,
                          'communeId': _selectedCommune?.id,
                        });
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(l10n.paidNothing, style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _amountController,
                decoration: InputDecoration(
                  labelText: l10n.paidAmount,
                  prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                  border: const OutlineInputBorder(),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
                keyboardType: TextInputType.number,
                onChanged: (value) {
                  _paid = double.tryParse(value) ?? 0;
                },
              ),
              const SizedBox(height: 16),
            ],

            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: () {
                  if (_isCreatingNewClient) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Veuillez enregistrer le client d\'abord.')));
                    return;
                  }
                  Navigator.pop(context, {
                    'paid': widget.isPreOrder ? 0.0 : _paid,
                    'discount': widget.isPreOrder ? 0.0 : _discount,
                    'name': _nameController.text,
                    'phone': _phoneController.text,
                    'address': _selectedCustomerAddress,
                    'customerId': _selectedCustomerId,
                    'wilayaId': _selectedWilaya?.id,
                    'communeId': _selectedCommune?.id,
                  });
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text(
                    widget.isPreOrder ? 'Confirmer' : l10n.confirmOrder,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
