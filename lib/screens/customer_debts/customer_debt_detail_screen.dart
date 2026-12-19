import 'package:flutter/material.dart';
import '../../models/profile.dart';
import '../../widgets/debts/party_debt_detail_view.dart';

class CustomerDebtDetailScreen extends StatelessWidget {
  final Profile customer;

  const CustomerDebtDetailScreen({
    super.key,
    required this.customer,
  });

  @override
  Widget build(BuildContext context) {
    return PartyDebtDetailView(
      party: customer,
      partyType: 'customer',
    );
  }
}
