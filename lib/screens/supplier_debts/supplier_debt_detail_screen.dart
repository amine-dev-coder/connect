import 'package:flutter/material.dart';
import '../../models/profile.dart';
import '../../widgets/debts/party_debt_detail_view.dart';

class SupplierDebtDetailScreen extends StatelessWidget {
  final Profile supplier;

  const SupplierDebtDetailScreen({
    super.key,
    required this.supplier,
  });

  @override
  Widget build(BuildContext context) {
    return PartyDebtDetailView(
      party: supplier,
      partyType: 'supplier',
    );
  }
}
