import 'package:flutter/material.dart';
import '../models/wilaya.dart';
import '../models/commune.dart';
import '../services/supplier_service.dart';
import '../services/location_service.dart';

class SupplierCreationDialog extends StatefulWidget {
  final String? initialName;

  const SupplierCreationDialog({
    super.key,
    this.initialName,
  });

  @override
  State<SupplierCreationDialog> createState() => _SupplierCreationDialogState();
}

class _SupplierCreationDialogState extends State<SupplierCreationDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();

  List<Wilaya> _wilayas = [];
  List<Commune> _communes = [];
  Wilaya? _selectedWilaya;
  Commune? _selectedCommune;

  bool _isLoading = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _nameController.text = widget.initialName ?? '';
    _loadWilayas();
  }

  Future<void> _loadWilayas() async {
    setState(() => _isLoading = true);
    try {
      final locationService = LocationService();
      final wilayas = await locationService.getWilayas();
      if (mounted) {
        setState(() {
          _wilayas = wilayas;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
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

  Future<void> _saveSupplier() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Le nom du fournisseur est obligatoire.')),
      );
      return;
    }

    setState(() => _isSaving = true);

    try {
      final newSupplier = await SupplierService().createSupplier(
        name: name,
        phone: _phoneController.text.trim(),
        address: _addressController.text.trim(),
        wilayaId: _selectedWilaya?.id,
        communeId: _selectedCommune?.id,
      );

      if (mounted) {
        Navigator.pop(context, newSupplier);
      }
    } catch (e) {
      debugPrint('Failed to save supplier: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur: $e'), backgroundColor: Colors.red),
        );
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _addressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nouveau Fournisseur'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Nom du fournisseur *',
                prefixIcon: Icon(Icons.business),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Numéro de téléphone',
                prefixIcon: Icon(Icons.phone),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            if (_isLoading)
              const Center(child: CircularProgressIndicator())
            else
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
                          child: Text('${wilaya.id} - ${wilaya.nameLatin}', overflow: TextOverflow.ellipsis),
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
              decoration: const InputDecoration(
                labelText: 'Adresse détaillée',
                prefixIcon: Icon(Icons.location_on_outlined),
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        ElevatedButton.icon(
          onPressed: _isSaving ? null : _saveSupplier,
          icon: _isSaving 
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.save),
          label: Text(_isSaving ? 'Enregistrement...' : 'Enregistrer'),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );
  }
}
