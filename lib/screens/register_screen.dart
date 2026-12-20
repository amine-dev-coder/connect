import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../l10n/app_localizations.dart';
import '../models/commune.dart';
import '../models/wilaya.dart';
import '../services/auth_service.dart';
import '../services/location_service.dart';
import '../widgets/branded_app_bar.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _phoneController = TextEditingController();
  final _locationController = TextEditingController();
  bool _isLoading = false;
  bool _obscurePassword = true;

  List<Wilaya> _wilayas = [];
  List<Commune> _communes = [];
  Wilaya? _selectedWilaya;
  Commune? _selectedCommune;
  bool _locationsLoading = true;

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _phoneRegex = RegExp(r'^(?:\+?213|0)[2-9][0-9]{7,8}$');

  @override
  void initState() {
    super.initState();
    _loadWilayas();
  }

  Future<void> _loadWilayas() async {
    try {
      final wilayas = await LocationService().getWilayas();
      if (mounted) {
        setState(() {
          _wilayas = wilayas;
          _locationsLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _locationsLoading = false);
    }
  }

  Future<void> _onWilayaChanged(Wilaya? wilaya) async {
    setState(() {
      _selectedWilaya = wilaya;
      _selectedCommune = null;
      _communes = [];
    });
    if (wilaya == null) return;
    final communes = await LocationService().getCommunes(wilaya.id);
    if (mounted) {
      setState(() => _communes = communes);
    }
  }

  Future<void> _register() async {
    if (!_formKey.currentState!.validate()) return;

    if (_passwordController.text != _confirmPasswordController.text) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(AppLocalizations.of(context)!.passwordsDoNotMatch)),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      // Sign up with metadata that the Supabase trigger uses to populate public.profiles
      final trimmedName = _nameController.text.trim();
      await AuthService().signUp(
        _emailController.text.trim(),
        _passwordController.text.trim(),
        data: {
          'full_name': trimmedName,
          'name': trimmedName,
          'phone': _phoneController.text.trim(),
          'address': _locationController.text.trim(),
          if (_selectedWilaya != null) 'wilaya_id': _selectedWilaya!.id,
          if (_selectedCommune != null) 'commune_id': _selectedCommune!.id,
        },
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(AppLocalizations.of(context)!.registrationSuccess)),
        );
        Navigator.pop(context);
      }
    } on AuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _phoneController.dispose();
    _locationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: const BrandedAppBar(),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.signup,
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 32),
                TextFormField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    labelText: l10n.fullName,
                    prefixIcon: const Icon(Icons.person_outline),
                  ),
                  validator: (value) => value == null || value.trim().length < 2
                      ? 'Nom complet requis (min. 2 caractères)'
                      : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _emailController,
                  decoration: InputDecoration(
                    labelText: l10n.email,
                    prefixIcon: const Icon(Icons.email_outlined),
                  ),
                  keyboardType: TextInputType.emailAddress,
                  validator: (value) {
                    final trimmed = value?.trim() ?? '';
                    if (trimmed.isEmpty || !_emailRegex.hasMatch(trimmed)) {
                      return 'Adresse e-mail invalide';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _phoneController,
                  decoration: InputDecoration(
                    labelText: l10n.whatsappNumber,
                    prefixIcon: const Icon(Icons.phone_outlined),
                  ),
                  keyboardType: TextInputType.phone,
                  validator: (value) {
                    final clean =
                        (value ?? '').replaceAll(RegExp(r'[\s\-().]'), '');
                    if (clean.isEmpty || !_phoneRegex.hasMatch(clean)) {
                      return 'Numéro algérien invalide (ex: 0550123456)';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                if (_locationsLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(),
                  )
                else ...[
                  DropdownButtonFormField<Wilaya>(
                    initialValue: _selectedWilaya,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Wilaya',
                      prefixIcon: Icon(Icons.map_outlined),
                    ),
                    items: _wilayas
                        .map(
                          (w) => DropdownMenuItem<Wilaya>(
                            value: w,
                            child: Text(
                              '${w.id.toString().padLeft(2, '0')} - ${w.nameLatin}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _onWilayaChanged,
                    validator: (value) =>
                        value == null ? 'Sélectionnez une wilaya' : null,
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<Commune>(
                    initialValue: _selectedCommune,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Commune',
                      prefixIcon: Icon(Icons.location_city_outlined),
                    ),
                    items: _communes
                        .map(
                          (c) => DropdownMenuItem<Commune>(
                            value: c,
                            child: Text(
                              c.nameLatin,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _selectedWilaya == null
                        ? null
                        : (val) => setState(() => _selectedCommune = val),
                    validator: (value) =>
                        value == null ? 'Sélectionnez une commune' : null,
                  ),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _locationController,
                  decoration: InputDecoration(
                    labelText: l10n.location,
                    prefixIcon: const Icon(Icons.location_on_outlined),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Adresse requise'
                      : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: l10n.password,
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      icon: Icon(_obscurePassword
                          ? Icons.visibility_off
                          : Icons.visibility),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                  validator: (value) => value == null || value.length < 6
                      ? 'Minimum 6 caractères'
                      : null,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _confirmPasswordController,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: l10n.confirmPassword,
                    prefixIcon: const Icon(Icons.lock_reset),
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Confirmation requise';
                    }
                    if (value != _passwordController.text) {
                      return l10n.passwordsDoNotMatch;
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 32),
                _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : ElevatedButton(
                        onPressed: _register,
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primary,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                        child: Text(
                          l10n.signup,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
