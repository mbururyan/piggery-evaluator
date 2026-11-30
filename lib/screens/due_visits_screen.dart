import 'package:flutter/material.dart';

import '../models/farmer.dart';
import '../services/auth_service.dart';
import '../services/due_visits.dart';
import '../services/session_service.dart';
import '../theme/app_theme.dart';
import '../widgets/empty_state.dart';
import '../widgets/eo_filter.dart';
import '../widgets/farmer_card.dart';

/// "Due for a visit", from the drawer: farmers last visited more than
/// four months ago, longest ago first, then (folded away) those with no
/// visit on record yet.
///
/// An EO sees their own farmers. An admin (26 Nov) sees every EO's,
/// narrowed by the shared EO filter, with each card naming the EO, and
/// the list grouped by how long it's been (4–6 months, 6–12, over a year)
/// so "how long since anyone went" is readable at a glance.
class DueVisitsScreen extends StatelessWidget {
  const DueVisitsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final uid = AuthService.instance.currentUser?.uid;
    final admin = SessionService.instance.profile.isAdmin;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.page,
        foregroundColor: AppColors.ink,
        titleSpacing: 0,
        title: const Text('Due for a visit',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: ValueListenableBuilder<DueVisits?>(
        valueListenable: DueVisitsService.instance.due,
        builder: (context, due, _) {
          if (due == null) {
            return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
          }
          Widget card(Farmer f) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FarmerCard(farmer: f, currentUid: uid, showEo: admin),
              );

          return ListView(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
            children: [
              if (admin) ...[
                const Align(alignment: Alignment.centerLeft, child: EoFilterChip()),
                const SizedBox(height: 10),
              ],
              Text(
                '${admin ? 'Farmers' : 'Your farmers'} last visited more than '
                '${due.months} months ago, longest ago first.',
                style: const TextStyle(fontSize: 12.5, color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              if (due.overdue.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: EmptyState(
                    icon: Icons.event_available_outlined,
                    title: 'Nobody is overdue',
                    message: 'Every farmer with a visit on record was seen recently.',
                  ),
                )
              else if (!admin)
                for (final f in due.overdue) card(f)
              else
                // Longest ago first, so the groups run oldest → newest:
                // "Over a year" heads the list, where it needs attention.
                for (final (title, farmers) in _groups(due))
                  if (farmers.isNotEmpty) ...[
                    _GroupHeader(title: title, count: farmers.length),
                    for (final f in farmers) card(f),
                  ],
              if (due.never.isNotEmpty) ...[
                const SizedBox(height: 8),
                _NeverVisited(
                  count: due.never.length,
                  children: [for (final f in due.never) card(f)],
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  /// Splits the overdue list by months since the last visit. Calendar
  /// months, the same way "due" itself is worked out.
  static List<(String, List<Farmer>)> _groups(DueVisits due) {
    final now = DateTime.now();
    final sixAgo = DateTime(now.year, now.month - 6, now.day);
    final yearAgo = DateTime(now.year - 1, now.month, now.day);
    final overYear = <Farmer>[], sixTo12 = <Farmer>[], recent = <Farmer>[];
    for (final f in due.overdue) {
      final last = f.summary!.lastVisitDate!; // overdue implies a visit date
      if (last.isBefore(yearAgo)) {
        overYear.add(f);
      } else if (last.isBefore(sixAgo)) {
        sixTo12.add(f);
      } else {
        recent.add(f);
      }
    }
    return [
      ('Over a year', overYear),
      ('6–12 months', sixTo12),
      ('${due.months}–6 months', recent),
    ];
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.title, required this.count});
  final String title;
  final int count;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
        child: Row(children: [
          Text('Not visited for $title',
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.ink)),
          const Spacer(),
          Text('$count ${count == 1 ? 'farmer' : 'farmers'}',
              style: const TextStyle(fontSize: 12, color: AppColors.muted)),
        ]),
      );
}

/// Folded by default: a long list the EO opens on purpose, not a wall
/// under the overdue farmers.
class _NeverVisited extends StatelessWidget {
  const _NeverVisited({required this.count, required this.children});
  final int count;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Theme(
      // copyWith, not a fresh ThemeData: a bare one resets the app theme.
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        childrenPadding: EdgeInsets.zero,
        iconColor: AppColors.muted,
        collapsedIconColor: AppColors.muted,
        title: Text('No visit on record ($count)',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: const Text(
          'Never visited in the app, and not in the imported paper visits.',
          style: TextStyle(fontSize: 11.5, color: AppColors.muted),
        ),
        children: children,
      ),
    );
  }
}