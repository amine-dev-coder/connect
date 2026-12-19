import 'package:flutter/material.dart';
import '../models/enums.dart';
import '../models/profile.dart';
import '../services/profile_service.dart';
import '../utils/formatters.dart';

class PreOrderSaveDialog extends StatefulWidget {
  final String preOrderType; // 'devis' or 'bon_commande'
  final bool isEdit;
  final double subtotalAmount;
  final double initialDiscount;
  final DateTime? initialValidUntil;
  final String initialStatus;
  final String? initialNotes;
  final String? initialPartyId;
  final String? initialPartyName;
  final String? initialPartyPhone;

  const PreOrderSaveDialog({
    super.key,
    required this.preOrderType,
    this.isEdit = false,
    required this.subtotalAmount,
    this.initialDiscount = 0.0,
    this.initialValidUntil,
    this.initialStatus = 'Brouillon',
    this.initialNotes,
    this.initialPartyId,
    this.initialPartyName,
    this.initialPartyPhone,
  });

  @override
  State<PreOrderSaveDialog> createState() => _PreOrderSaveDialogState();
}

class _PreOrderSaveDialogState extends State<PreOrderSaveDialog> {
  final _discountController = TextEditingController();
  final _notesController = TextEditingController();
  final _clientSearchController = TextEditingController();
  final _clientPhoneController = TextEditingController();

  late DateTime _validUntil;
  late String _status;
  double _discount = 0.0;

  String? _selectedPartyId;
  String _partyName = '';
  String _partyPhone = '';
  List<Profile> _clientResults = [];
  bool _isSaving = false;

  bool get _isDevis => widget.preOrderType == 'devis';

  List<String> get _allowedStatuses => widget.isEdit
      ? const ['Brouillon', 'Envoyé', 'Confirmé', 'Refusé', 'Annulé']
      : const ['Brouillon', 'Envoyé', 'Confirmé'];

  @override
  void initState() {
    super.initState();
    _discount = widget.initialDiscount.clamp(0.0, widget.subtotalAmount);
    _discountController.text = _discount == 0
        ? ''
        : _discount.toStringAsFixed(2).replaceAll(RegExp(r'\.?0+$'), '');
    _validUntil = widget.initialValidUntil ??
        DateTime.now().add(const Duration(days: 30));
    _status = _allowedStatuses.contains(widget.initialStatus)
        ? widget.initialStatus
        : 'Brouillon';
    _notesController.text = widget.initialNotes ?? '';

    _selectedPartyId = widget.initialPartyId;
    _partyName = widget.initialPartyName ?? '';
    _partyPhone = widget.initialPartyPhone ?? '';
    _clientSearchController.text = _partyName;
    _clientPhoneController.text = _partyPhone;

    if (_isDevis &&
        _selectedPartyId != null &&
        _selectedPartyId!.isNotEmpty &&
        _partyName.isEmpty) {
      _hydrateInitialClient();
    }
  }

  Future<void> _hydrateInitialClient() async {
    try {
      final profile = await ProfileService().getProfileOffline(_selectedPartyId!) ??
          await ProfileService().getProfile(_selectedPartyId!);
      if (profile != null && mounted) {
        setState(() {
          _partyName = profile.name;
          _partyPhone = profile.phone ?? '';
          _clientSearchController.text = profile.name;
          _clientPhoneController.text = _partyPhone;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _discountController.dispose();
    _notesController.dispose();
    _clientSearchController.dispose();
    _clientPhoneController.dispose();
    super.dispose();
  }

  Future<void> _searchClients(String query) async {
    if (query.trim().isEmpty) {
      if (mounted) setState(() => _clientResults = []);
      return;
    }
    final res = await ProfileService().searchProfiles(query.trim(), role: UserRole.customer);
    if (mounted) {
      setState(() => _clientResults = res);
    }
  }

  double get _netTotal {
    final val = widget.subtotalAmount - _discount;
    return val < 0 ? 0.0 : ((val * 100).roundToDouble() / 100.0);
  }

  Future<void> _confirm() async {
    if (_isDevis) {
      final trimmedName = _clientSearchController.text.trim();
      if ((_selectedPartyId == null || _selectedPartyId!.isEmpty) &&
          trimmedName.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Veuillez sélectionner ou saisir un client.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      if (_selectedPartyId == null || _selectedPartyId!.isEmpty) {
        setState(() => _isSaving = true);
        try {
          _selectedPartyId = await ProfileService().getOrCreateCustomer(
            name: trimmedName,
            phone: _clientPhoneController.text.trim(),
            address: '',
          );
          _partyName = trimmedName;
          _partyPhone = _clientPhoneController.text.trim();
        } catch (e) {
          if (mounted) {
            setState(() => _isSaving = false);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Erreur client: $e'), backgroundColor: Colors.red),
            );
          }
          return;
        }
      }
    }

    if (!mounted) return;
    Navigator.of(context).pop({
      'partyId': _selectedPartyId,
      'name': _partyName.isNotEmpty ? _partyName : _clientSearchController.text.trim(),
      'phone': _partyPhone,
      'discount': ((_discount * 100).roundToDouble() / 100.0),
      'validUntil': _validUntil,
      'status': _status,
      'notes': _notesController.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) {
    final String title = widget.isEdit
        ? (_isDevis ? 'Enregistrer modifications Proforma' : 'Enregistrer modifications BC')
        : (_isDevis ? 'Nouvelle Facture Proforma' : 'Nouveau Bon de Commande');

    return AlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Party section
              if (_isDevis) ...[
                TextField(
                  controller: _clientSearchController,
                  decoration: InputDecoration(
                    labelText: 'Client *',
                    prefixIcon: const Icon(Icons.person_outline),
                    suffixIcon: _selectedPartyId != null && _selectedPartyId!.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              setState(() {
                                _selectedPartyId = null;
                                _partyName = '';
                                _partyPhone = '';
                                _clientSearchController.clear();
                                _clientPhoneController.clear();
                                _clientResults = [];
                              });
                            },
                          )
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    isDense: true,
                  ),
                  onChanged: (val) {
                    setState(() {
                      if (_selectedPartyId != null && val != _partyName) {
                        _selectedPartyId = null;
                      }
                    });
                    _searchClients(val);
                  },
                ),
                if (_clientResults.isNotEmpty && _selectedPartyId == null)
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    constraints: const BoxConstraints(maxHeight: 150),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _clientResults.length,
                      itemBuilder: (ctx, i) {
                        final c = _clientResults[i];
                        return ListTile(
                          dense: true,
                          title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: c.phone != null && c.phone!.isNotEmpty ? Text(c.phone!) : null,
                          onTap: () {
                            setState(() {
                              _selectedPartyId = c.id;
                              _partyName = c.name;
                              _partyPhone = c.phone ?? '';
                              _clientSearchController.text = c.name;
                              _clientPhoneController.text = _partyPhone;
                              _clientResults = [];
                            });
                          },
                        );
                      },
                    ),
                  ),
                if (_selectedPartyId == null) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _clientPhoneController,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'Téléphone (si nouveau client)',
                      prefixIcon: const Icon(Icons.phone_outlined),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      isDense: true,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.indigo.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.indigo.shade100),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.local_shipping_outlined, color: Colors.indigo, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Fournisseur : $_partyName',
                          style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.indigo),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Totals summary card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.blue.shade100),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Sous-total :', style: TextStyle(color: Colors.black87)),
                        Text(formatCurrency(widget.subtotalAmount), style: const TextStyle(fontWeight: FontWeight.w600)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Total Net :', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                        Text(
                          formatCurrency(_netTotal),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Global discount
              TextField(
                controller: _discountController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Remise globale (DA)',
                  hintText: '0',
                  prefixIcon: const Icon(Icons.discount_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
                onChanged: (val) {
                  final parsed = double.tryParse(val.replaceAll(',', '.')) ?? 0.0;
                  setState(() {
                    _discount = parsed.clamp(0.0, widget.subtotalAmount);
                  });
                },
              ),
              const SizedBox(height: 12),

              // Valid until + Status row
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _validUntil,
                    firstDate: DateTime.now().subtract(const Duration(days: 30)),
                    lastDate: DateTime.now().add(const Duration(days: 365 * 5)),
                  );
                  if (picked != null && mounted) {
                    setState(() => _validUntil = picked);
                  }
                },
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'Valable jusqu\'au',
                    prefixIcon: const Icon(Icons.event_outlined),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    isDense: true,
                  ),
                  child: Text(
                    '${_validUntil.year.toString().padLeft(4, '0')}-${_validUntil.month.toString().padLeft(2, '0')}-${_validUntil.day.toString().padLeft(2, '0')}',
                  ),
                ),
              ),
              const SizedBox(height: 12),

              DropdownButtonFormField<String>(
                initialValue: _status,
                decoration: InputDecoration(
                  labelText: 'Statut du document',
                  prefixIcon: const Icon(Icons.flag_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
                items: _allowedStatuses
                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                    .toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _status = val);
                },
              ),
              const SizedBox(height: 12),

              TextField(
                controller: _notesController,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: 'Notes / Conditions',
                  prefixIcon: const Icon(Icons.notes_outlined),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(null),
          child: const Text('Annuler'),
        ),
        ElevatedButton(
          onPressed: _isSaving ? null : _confirm,
          child: _isSaving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Enregistrer'),
        ),
      ],
    );
  }
}
