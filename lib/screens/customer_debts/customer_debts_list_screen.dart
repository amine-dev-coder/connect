import 'package:flutter/material.dart';
import '../../widgets/debts/debts_workspace_view.dart';

class CustomerDebtsListScreen extends StatelessWidget {
  const CustomerDebtsListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const DebtsWorkspaceView(partyType: 'customer');
  }
}
