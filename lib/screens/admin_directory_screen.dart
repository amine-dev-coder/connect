import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/commune.dart';
import '../services/admin_directory_service.dart';
import '../services/location_service.dart';
import '../services/storage_service.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class AdminDirectoryScreen extends StatefulWidget {
  const AdminDirectoryScreen({super.key});

  @override
  State<AdminDirectoryScreen> createState() => _AdminDirectoryScreenState();
}

class _AdminDirectoryScreenState extends State<AdminDirectoryScreen> {
  static const Color _slate900 = Color(0xFF0F172A);
  static const Color _slate800 = Color(0xFF1E293B);
  static const Color _indigo600 = Color(0xFF4F46E5);
  static const Color _emerald600 = Color(0xFF059669);
  static const Color _amber600 = Color(0xFFD97706);
  static const Color _crimson600 = Color(0xFFDC2626);

  final AdminDirectoryService _directoryService = AdminDirectoryService();
  final LocationService _locationService = LocationService();
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;

  bool _isAuthorizedAdmin = false;
  String? _currentUserId;
  String _activeTab = 'staff'; // 'staff' | 'customer' | 'supplier'
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _error;

  AdminDirectoryWorkspace _workspace = const AdminDirectoryWorkspace();
  final List<DirectoryMember> _items = [];
  int _page = 1;
  bool _hasMore = false;

  @override
  void initState() {
    super.initState();
    final uid = Supabase.instance.client.auth.currentUser?.id;
    _currentUserId = uid;
    final role = uid != null ? StorageService().getUserRoleForUser(uid) : null;
    if (role == 'admin') {
      _isAuthorizedAdmin = true;
      _loadWorkspace(reset: true);
    } else {
      _isAuthorizedAdmin = false;
      _isLoading = false;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadWorkspace({bool reset = true}) async {
    if (!_isAuthorizedAdmin) return;
    if (reset) {
      setState(() {
        _page = 1;
        _isLoading = _items.isEmpty;
        _error = null;
      });
    } else {
      if (_isLoadingMore || !_hasMore) return;
      setState(() => _isLoadingMore = true);
    }

    try {
      if (reset && _items.isEmpty) {
        final cached = await _directoryService.getCachedWorkspace(_activeTab);
        if (cached != null && mounted) {
          setState(() {
            _workspace = cached;
            _items
              ..clear()
              ..addAll(cached.items);
            _hasMore = cached.hasMore;
            _isLoading = false;
          });
        }
      }

      final targetPage = reset ? 1 : _page + 1;
      final res = await _directoryService.getWorkspace(
        tab: _activeTab,
        search: _searchCtrl.text,
        page: targetPage,
      );

      if (!mounted) return;
      setState(() {
        _workspace = res;
        if (reset) {
          _items
            ..clear()
            ..addAll(res.items);
        } else {
          _items.addAll(res.items);
        }
        _page = res.page;
        _hasMore = res.hasMore;
        _isLoading = false;
        _isLoadingMore = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
        _isLoadingMore = false;
      });
    }
  }

  void _switchTab(String tab) {
    if (_activeTab == tab) return;
    setState(() {
      _activeTab = tab;
      _items.clear();
      _hasMore = false;
    });
    _loadWorkspace(reset: true);
  }

  Future<void> _toggleStaffActive(DirectoryMember member) async {
    if (member.id == _currentUserId) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible de désactiver votre propre compte.'),
          backgroundColor: _amber600,
        ),
      );
      return;
    }

    final nextActive = !member.isActive;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          nextActive ? 'Réactiver le compte ?' : 'Désactiver le compte ?',
        ),
        content: Text(
          nextActive
              ? 'Voulez-vous réactiver l\'accès de ${member.name} (${member.role}) ?'
              : 'Voulez-vous bloquer l\'accès de ${member.name} (${member.role}) ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: nextActive ? _emerald600 : _crimson600,
              foregroundColor: Colors.white,
            ),
            child: Text(nextActive ? 'Réactiver' : 'Désactiver'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _directoryService.updateStaffMember(
        userId: member.id,
        isActive: nextActive,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextActive
                ? '${member.name} réactivé.'
                : '${member.name} désactivé.',
          ),
          backgroundColor: _emerald600,
        ),
      );
      _loadWorkspace(reset: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: _crimson600,
        ),
      );
    }
  }

  Future<void> _changeStaffRole(DirectoryMember member, bool isDark) async {
    if (member.id == _currentUserId) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Impossible de modifier votre propre rôle.'),
          backgroundColor: _amber600,
        ),
      );
      return;
    }

    String chosen = member.role;
    final confirmed = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: isDark ? _slate900 : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Rôle pour ${member.name}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : _slate900,
                ),
              ),
              const SizedBox(height: 12),
              RadioGroup<String>(
                groupValue: chosen,
                onChanged: (v) {
                  if (v != null) setModalState(() => chosen = v);
                },
                child: const Column(
                  children: [
                    RadioListTile<String>(
                      value: 'driver',
                      title: Text('Livreur / Vendeur'),
                      subtitle: Text('POS, caisse livreur, livraisons'),
                    ),
                    RadioListTile<String>(
                      value: 'admin',
                      title: Text('Administrateur'),
                      subtitle: Text('Accès complet gestion & finances'),
                    ),
                    RadioListTile<String>(
                      value: 'customer',
                      title: Text('Rétrograder en Client'),
                      subtitle: Text('Retire les accès personnel / caisse'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, chosen),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _slate900,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text(
                  'Enregistrer le rôle',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed == null || confirmed == member.role) return;
    try {
      await _directoryService.updateStaffMember(
        userId: member.id,
        role: confirmed,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Rôle mis à jour pour ${member.name}.'),
          backgroundColor: _emerald600,
        ),
      );
      _loadWorkspace(reset: true);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: _crimson600,
        ),
      );
    }
  }

  Future<void> _openPartyEditorModal({
    DirectoryMember? existing,
    required String partyType,
  }) async {
    final wilayas = await _locationService.getWilayas();
    List<Commune> communes = existing?.wilayaId != null
        ? await _locationService.getCommunes(existing!.wilayaId!)
        : [];
    if (!mounted) return;

    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final addressCtrl = TextEditingController(text: existing?.address ?? '');
    final contactCtrl =
        TextEditingController(text: existing?.contactName ?? '');
    final rcCtrl = TextEditingController(text: existing?.rc ?? '');
    final nifCtrl = TextEditingController(text: existing?.nif ?? '');

    int? selectedWilayaId = existing?.wilayaId;
    int? selectedCommuneId = existing?.communeId;
    if (selectedWilayaId != null &&
        !wilayas.any((w) => w.id == selectedWilayaId)) {
      selectedWilayaId = null;
      selectedCommuneId = null;
      communes = [];
    }
    if (selectedCommuneId != null &&
        !communes.any((c) => c.id == selectedCommuneId)) {
      selectedCommuneId = null;
    }

    bool saving = false;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final labelType = partyType == 'supplier' ? 'Fournisseur' : 'Client';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? _slate900 : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(
            18,
            16,
            18,
            24 + MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: Form(
            key: formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          existing == null
                              ? 'Nouveau $labelType'
                              : 'Modifier $labelType',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: isDark ? Colors.white : _slate900,
                          ),
                        ),
                      ),
                      if (existing != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _indigo600.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'Solde : ${formatCurrency(existing.totalDebt)}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: _indigo600,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Nom / Raison sociale *',
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? 'Nom requis' : null,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: phoneCtrl,
                          keyboardType: TextInputType.phone,
                          decoration:
                              const InputDecoration(labelText: 'Téléphone'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: contactCtrl,
                          decoration:
                              const InputDecoration(labelText: 'Contact'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: addressCtrl,
                    decoration: const InputDecoration(labelText: 'Adresse'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          initialValue: selectedWilayaId,
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Wilaya'),
                          items: [
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('-'),
                            ),
                            ...wilayas.map(
                              (w) => DropdownMenuItem<int?>(
                                value: w.id,
                                child: Text(
                                  '${w.id} - ${w.nameLatin}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (wId) async {
                            final nextCommunes = wId != null
                                ? await _locationService.getCommunes(wId)
                                : <Commune>[];
                            setModalState(() {
                              selectedWilayaId = wId;
                              communes = nextCommunes;
                              selectedCommuneId = null;
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          initialValue: selectedCommuneId,
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Commune'),
                          items: [
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('-'),
                            ),
                            ...communes.map(
                              (c) => DropdownMenuItem<int?>(
                                value: c.id,
                                child: Text(
                                  c.nameLatin,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (cId) =>
                              setModalState(() => selectedCommuneId = cId),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: rcCtrl,
                          decoration: const InputDecoration(labelText: 'N° RC'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: nifCtrl,
                          decoration:
                              const InputDecoration(labelText: 'N° NIF'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  ElevatedButton(
                    onPressed: saving
                        ? null
                        : () async {
                            if (!formKey.currentState!.validate()) return;
                            setModalState(() => saving = true);
                            try {
                              await _directoryService.upsertParty(
                                id: existing?.id,
                                partyType: partyType,
                                name: nameCtrl.text,
                                phone: phoneCtrl.text,
                                address: addressCtrl.text,
                                wilayaId: selectedWilayaId,
                                communeId: selectedCommuneId,
                                contactName: contactCtrl.text,
                                rc: rcCtrl.text,
                                nif: nifCtrl.text,
                              );
                              if (!ctx.mounted) return;
                              Navigator.pop(ctx);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      existing == null
                                          ? '$labelType créé.'
                                          : '$labelType mis à jour.',
                                    ),
                                    backgroundColor: _emerald600,
                                  ),
                                );
                                _loadWorkspace(reset: true);
                              }
                            } catch (e) {
                              setModalState(() => saving = false);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      e
                                          .toString()
                                          .replaceFirst('Exception: ', ''),
                                    ),
                                    backgroundColor: _crimson600,
                                  ),
                                );
                              }
                            }
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _slate900,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      saving ? 'Enregistrement...' : 'Enregistrer',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    nameCtrl.dispose();
    phoneCtrl.dispose();
    addressCtrl.dispose();
    contactCtrl.dispose();
    rcCtrl.dispose();
    nifCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B1120) : const Color(0xFFF1F5F9);

    if (!_isAuthorizedAdmin) {
      return Scaffold(
        backgroundColor: bgColor,
        appBar: AppBar(
          title: const Text('Équipe & Tiers'),
          backgroundColor: isDark ? _slate900 : Colors.white,
          foregroundColor: isDark ? Colors.white : _slate900,
          elevation: 0,
        ),
        body: const Center(
          child: Text(
            'Accès réservé à l\'administrateur',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        title: const Text(
          'Équipe & Tiers',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: isDark ? _slate900 : Colors.white,
        foregroundColor: isDark ? Colors.white : _slate900,
        elevation: 0,
        scrolledUnderElevation: 1,
        actions: [
          IconButton(
            tooltip: 'Actualiser',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _loadWorkspace(reset: true),
          ),
        ],
      ),
      floatingActionButton: _activeTab == 'staff'
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openPartyEditorModal(partyType: _activeTab),
              backgroundColor: _indigo600,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_rounded),
              label: Text(
                _activeTab == 'supplier'
                    ? 'Nouveau Fournisseur'
                    : 'Nouveau Client',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
      body: Column(
        children: [
          OfflineBanner(
            isAdmin: true,
            onReconnect: () => _loadWorkspace(reset: true),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _loadWorkspace(reset: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 88),
                children: [
                  _buildHeaderSummaryCard(),
                  const SizedBox(height: 12),
                  _buildTabsAndSearch(isDark),
                  const SizedBox(height: 12),
                  if (_isLoading)
                    const Padding(
                      padding: EdgeInsets.all(36),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_error != null && _items.isEmpty)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Erreur : $_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: _crimson600),
                        ),
                      ),
                    )
                  else if (_items.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: isDark ? _slate900 : Colors.white,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Center(
                        child: Text(
                          'Aucun enregistrement trouvé.',
                          style: TextStyle(color: Color(0xFF64748B)),
                        ),
                      ),
                    )
                  else
                    ..._items.map((m) => _buildMemberCard(m, isDark)),
                  if (_hasMore) ...[
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _isLoadingMore
                          ? null
                          : () => _loadWorkspace(reset: false),
                      icon: const Icon(Icons.expand_more_rounded),
                      label: Text(
                        _isLoadingMore
                            ? 'Chargement...'
                            : 'Charger plus (${_items.length} / ${_workspace.totalCount})',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderSummaryCard() {
    final c = _workspace.counts;
    return Container(
      padding: const EdgeInsets.all(16),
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
                  'RÉPERTOIRE CENTRALISÉ',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ),
              if (_workspace.isFromCache)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _amber600.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Cache',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFFBBF24),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _summaryBox(
                'Équipe active',
                '${c.activeStaffCount} / ${c.staffCount}',
              ),
              const SizedBox(width: 8),
              _summaryBox('Clients', '${c.customerCount}'),
              const SizedBox(width: 8),
              _summaryBox('Fournisseurs', '${c.supplierCount}'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryBox(String label, String value) {
    return Expanded(
      child: Container(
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabsAndSearch(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? _slate900 : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              _tabPill('staff', 'Équipe', isDark),
              const SizedBox(width: 8),
              _tabPill('customer', 'Clients', isDark),
              const SizedBox(width: 8),
              _tabPill('supplier', 'Fournisseurs', isDark),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: 'Rechercher nom, téléphone, wilaya, NIF...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        _loadWorkspace(reset: true);
                      },
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              filled: true,
              fillColor: isDark ? _slate800 : const Color(0xFFF1F5F9),
            ),
            onChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(
                const Duration(milliseconds: 350),
                () => _loadWorkspace(reset: true),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _tabPill(String code, String label, bool isDark) {
    final selected = _activeTab == code;
    return Expanded(
      child: GestureDetector(
        onTap: () => _switchTab(code),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? _slate900
                : (isDark ? _slate800 : const Color(0xFFF1F5F9)),
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: selected
                  ? Colors.white
                  : (isDark ? Colors.white70 : const Color(0xFF475569)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMemberCard(DirectoryMember m, bool isDark) {
    final bg = isDark ? _slate900 : Colors.white;
    final border = isDark ? Colors.white10 : const Color(0xFFE2E8F0);
    final isStaff = _activeTab == 'staff';
    final isSelf = m.id == _currentUserId;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: _indigo600.withValues(alpha: 0.14),
                child: Text(
                  m.name.isNotEmpty ? m.name[0].toUpperCase() : '?',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: _indigo600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            m.name.isNotEmpty ? m.name : '(Sans nom)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: isDark ? Colors.white : _slate900,
                            ),
                          ),
                        ),
                        if (isSelf) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: _indigo600.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'Vous',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: _indigo600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (m.phone != null || m.email != null)
                      Text(
                        m.phone ?? m.email ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDark
                              ? Colors.white60
                              : const Color(0xFF64748B),
                        ),
                      ),
                  ],
                ),
              ),
              if (isStaff) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (m.role == 'admin' ? _indigo600 : _amber600)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    m.role == 'admin' ? 'Admin' : 'Livreur',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: m.role == 'admin' ? _indigo600 : _amber600,
                    ),
                  ),
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: (m.totalDebt > 0 ? _crimson600 : _emerald600)
                        .withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    formatCurrency(m.totalDebt),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: m.totalDebt > 0 ? _crimson600 : _emerald600,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (!isStaff &&
              (m.wilayaName != null ||
                  m.rc != null ||
                  m.nif != null ||
                  m.address != null)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                if (m.wilayaName != null)
                  Text(
                    m.communeName != null
                        ? '${m.wilayaName} • ${m.communeName}'
                        : m.wilayaName!,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isDark ? Colors.white60 : const Color(0xFF475569),
                    ),
                  ),
                if (m.rc != null)
                  Text(
                    'RC: ${m.rc}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF64748B),
                    ),
                  ),
                if (m.nif != null)
                  Text(
                    'NIF: ${m.nif}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF64748B),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              if (isStaff) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: (m.isActive ? _emerald600 : _crimson600)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    m.isActive ? 'Actif' : 'Désactivé',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: m.isActive ? _emerald600 : _crimson600,
                    ),
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed:
                      isSelf ? null : () => _changeStaffRole(m, isDark),
                  icon: const Icon(Icons.manage_accounts_outlined, size: 16),
                  label: const Text('Rôle'),
                ),
                Switch.adaptive(
                  value: m.isActive,
                  activeTrackColor: _emerald600,
                  onChanged: isSelf ? null : (_) => _toggleStaffActive(m),
                ),
              ] else ...[
                if (m.contactName != null && m.contactName!.isNotEmpty)
                  Expanded(
                    child: Text(
                      'Contact : ${m.contactName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color:
                            isDark ? Colors.white60 : const Color(0xFF64748B),
                      ),
                    ),
                  )
                else
                  const Spacer(),
                TextButton.icon(
                  onPressed: () => _openPartyEditorModal(
                    existing: m,
                    partyType: _activeTab,
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Modifier'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
