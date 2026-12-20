import 'package:flutter/material.dart';
import '../services/cash_register_service.dart';
import '../l10n/app_localizations.dart';
import '../utils/formatters.dart';
import '../widgets/offline_banner.dart';

class TransferCashScreen extends StatefulWidget {
  final CashRegisterData currentRegister;

  const TransferCashScreen({super.key, required this.currentRegister});

  @override
  State<TransferCashScreen> createState() => _TransferCashScreenState();
}

class _TransferCashScreenState extends State<TransferCashScreen> {
  final _cashService = CashRegisterService();
  final _amountController = TextEditingController();

  List<CashRegisterData> _targetRegisters = [];
  CashRegisterData? _selectedTarget;
  bool _isLoading = true;
  bool _isTransferring = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadOpenRegisters();
    _amountController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _loadOpenRegisters() async {
    setState(() => _isLoading = true);
    try {
      final registers = await _cashService.getOpenRegisters();
      if (!mounted) return;
      setState(() {
        _targetRegisters = registers;
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  bool get _isValid {
    if (_selectedTarget == null) return false;
    final amount = double.tryParse(_amountController.text);
    if (amount == null || amount <= 0) return false;
    if (amount > widget.currentRegister.expectedBalance) return false;
    return true;
  }

  Future<void> _processTransfer() async {
    if (!_isValid) return;

    final amount = double.parse(_amountController.text);
    final target = _selectedTarget!;
    final l10n = AppLocalizations.of(context)!;
    
    // Default fallback names
    final myName = widget.currentRegister.driverName ?? 'Driver';
    final targetName = target.driverName ?? 'Driver';

    setState(() => _isTransferring = true);

    try {
      await _cashService.transferCash(
        widget.currentRegister.id,
        target.id,
        amount,
        l10n.transferTo(targetName),
        l10n.transferFrom(myName),
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.transferCompleted),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context, true); // true indicates success
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isTransferring = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.transferBetweenRegisters),
        elevation: 0,
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
      ),
      backgroundColor: Colors.grey[100],
      body: Column(
        children: [
          OfflineBanner(isAdmin: false, onReconnect: _loadOpenRegisters),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.error_outline, size: 60, color: Colors.red),
                      const SizedBox(height: 16),
                      Text(_error!, style: const TextStyle(color: Colors.red)),
                      const SizedBox(height: 16),
                      ElevatedButton(
                        onPressed: _loadOpenRegisters,
                        child: Text(l10n.retry),
                      ),
                    ],
                  ),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Current Register Info
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Theme.of(context).primaryColor),
                        ),
                        child: Column(
                          children: [
                            Text(
                              l10n.currentRegister,
                              style: TextStyle(
                                color: Theme.of(context).primaryColor,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              widget.currentRegister.driverName ?? 'Driver',
                              style: const TextStyle(fontSize: 18),
                            ),
                            const Divider(height: 24),
                            Text(
                              l10n.currentBalance,
                              style: TextStyle(color: Colors.grey[600]),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              formatCurrency(widget.currentRegister.expectedBalance),
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).primaryColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),

                      // Target Register Selection
                      Text(
                        l10n.selectTargetRegister,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 12),
                      if (_targetRegisters.isEmpty) ...[
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'No other open registers found',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey[600]),
                          ),
                        ),
                      ] else ...[
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: RadioGroup<CashRegisterData>(
                            groupValue: _selectedTarget,
                            onChanged: (value) {
                              setState(() => _selectedTarget = value);
                            },
                            child: Column(
                              children: _targetRegisters.map((reg) {
                                return RadioListTile<CashRegisterData>(
                                  title: Text(reg.driverName ?? 'Unknown Driver'),
                                  subtitle: Text(formatCurrency(reg.expectedBalance)),
                                  value: reg,
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),

                      // Amount Input
                      Text(
                        l10n.amountToTransfer,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _amountController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          hintText: '0.00',
                          suffixText: 'DA',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          errorText: _buildAmountError(),
                        ),
                      ),
                      const SizedBox(height: 32),

                      // Action Buttons
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _isTransferring ? null : () => Navigator.pop(context),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: Text(l10n.cancel),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            flex: 2,
                            child: ElevatedButton(
                              onPressed: _isTransferring || !_isValid ? null : _processTransfer,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Theme.of(context).primaryColor,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: _isTransferring
                                  ? const SizedBox(
                                      height: 20,
                                      width: 20,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(
                                      l10n.confirmTransfer,
                                      style: const TextStyle(fontWeight: FontWeight.bold),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
          ),
        ],
      ),
    );
  }

  String? _buildAmountError() {
    final amountText = _amountController.text;
    if (amountText.isEmpty) return null;
    final amount = double.tryParse(amountText);
    if (amount == null) return AppLocalizations.of(context)!.invalidAmount;
    if (amount <= 0) return AppLocalizations.of(context)!.invalidAmount;
    if (amount > widget.currentRegister.expectedBalance) {
      return AppLocalizations.of(context)!.insufficientBalance;
    }
    return null;
  }
}
