import 'package:flutter/material.dart';
import '../../widgets/debts/debts_workspace_view.dart';

class SupplierDebtsListScreen extends StatelessWidget {
  const SupplierDebtsListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const DebtsWorkspaceView(partyType: 'supplier');
  }
}
