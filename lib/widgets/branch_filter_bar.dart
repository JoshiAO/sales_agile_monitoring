import 'package:flutter/material.dart';
import 'package:compact_sales_monitoring/models/branch_model.dart';
import 'package:compact_sales_monitoring/models/user_model.dart';
import 'package:compact_sales_monitoring/services/branch_scope_helper.dart';

/// Reusable responsive Branch filter dropdown shown when the current viewer has
/// access to multiple branches (Superuser, multi-branch Admin/Manager/Supervisor).
class BranchFilterDropdown extends StatelessWidget {
  final List<CompanyBranch> visibleBranches;
  final AppUser viewer;
  final String? selectedBranchFilter;
  final ValueChanged<String> onChanged;
  final bool compact;

  const BranchFilterDropdown({
    super.key,
    required this.visibleBranches,
    required this.viewer,
    required this.selectedBranchFilter,
    required this.onChanged,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!BranchScopeHelper.shouldShowBranchFilter(visibleBranches, viewer)) {
      return const SizedBox.shrink();
    }

    final currentValue = (selectedBranchFilter == null ||
            selectedBranchFilter!.isEmpty ||
            (selectedBranchFilter != BranchFilterValue.all &&
                selectedBranchFilter != BranchFilterValue.unassigned &&
                !visibleBranches.any((b) => b.id == selectedBranchFilter)))
        ? BranchFilterValue.all
        : selectedBranchFilter!;

    final items = <DropdownMenuItem<String>>[
      DropdownMenuItem<String>(
        value: BranchFilterValue.all,
        child: Text(
          viewer.role == UserRole.superuser
              ? 'All Branches'
              : 'All My Branches (${visibleBranches.length})',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      ...visibleBranches.map(
        (b) => DropdownMenuItem<String>(
          value: b.id,
          child: Text(b.displayLabel, overflow: TextOverflow.ellipsis),
        ),
      ),
      if (viewer.role == UserRole.superuser)
        const DropdownMenuItem<String>(
          value: BranchFilterValue.unassigned,
          child: Text('Unassigned Branch'),
        ),
    ];

    return Container(
      constraints: BoxConstraints(maxWidth: compact ? 200 : 250),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.indigo.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: currentValue,
          isDense: true,
          isExpanded: true,
          icon: Icon(
            Icons.account_tree_outlined,
            size: 17,
            color: Colors.indigo.shade700,
          ),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Colors.indigo.shade900,
          ),
          items: items,
          onChanged: (val) {
            if (val != null) onChanged(val);
          },
        ),
      ),
    );
  }
}

