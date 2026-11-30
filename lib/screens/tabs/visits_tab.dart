import 'package:flutter/material.dart';

import '../../constants/visit_template.dart';
import '../../models/visit.dart';
import '../../services/admin_data.dart';
import '../../services/auth_service.dart';
import '../../services/session_service.dart';
import '../../services/visit_service.dart';
import '../../theme/app_theme.dart';
import '../../utils/formatters.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/eo_filter.dart';
import '../../widgets/tab_header.dart';
import '../visit_detail_screen.dart';
import '../visit_hub_screen.dart';

enum _Filter { all, submitted, drafts }

/// Visits, newest first, grouped by FCL working week (ISO weeks, Mon–Sat).
///
/// An EO sees their own ("My visits"), from the phone's cache, offline
/// included. An admin (26 Nov) sees every EO's ("All visits"), narrowed by
/// the shared EO filter, with each card naming who made the visit. Admins
/// only see their OWN drafts: another EO's half-finished visit isn't a
/// visit yet.
class VisitsTab extends StatefulWidget {
  const VisitsTab({super.key});

  @override
  State<VisitsTab> createState() => _VisitsTabState();
}

class _VisitsTabState extends State<VisitsTab> {
  final _admin = SessionService.instance.profile.isAdmin;
  final _me = AuthService.instance.currentUser?.uid;

  // Made once: a new stream on every rebuild would re-subscribe and
  // flash the loading state each time a chip is tapped. Admins don't use
  // it: their visits come from AdminData, shared with the other tabs.
  late final Stream<List<Visit>>? _mine = _admin ? null : VisitService.instance.myVisits();
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    if (!_admin) {
      return StreamBuilder<List<Visit>>(
        stream: _mine,
        builder: (context, snap) => _content(snap.data),
      );
    }
    final data = AdminData.instance;
    return ValueListenableBuilder<List<Visit>?>(
      valueListenable: data.visits,
      builder: (context, all, _) => ValueListenableBuilder<String?>(
        valueListenable: data.eoFilter,
        builder: (context, eo, _) => _content(all
            ?.where((v) => eo == null || v.eoUid == eo)
            .where((v) => !v.isDraft || v.eoUid == _me)
            .toList()),
      ),
    );
  }

  Widget _content(List<Visit>? all) {
    final shown = all?.where((v) => switch (_filter) {
          _Filter.all => true,
          _Filter.submitted => !v.isDraft,
          _Filter.drafts => v.isDraft,
        }).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TabHeader(title: _admin ? 'All visits' : 'My visits', count: shown?.length),
          if (_admin) ...[
            const SizedBox(height: 6),
            const Align(alignment: Alignment.centerLeft, child: EoFilterChip()),
          ],
          const SizedBox(height: 6),
          Row(children: [
            for (final f in _Filter.values) ...[
              _FilterPill(
                label: switch (f) {
                  _Filter.all => 'All',
                  _Filter.submitted => 'Submitted',
                  // An admin's drafts list is theirs alone; say so.
                  _Filter.drafts => _admin ? 'My drafts' : 'Drafts',
                },
                selected: _filter == f,
                onTap: () => setState(() => _filter = f),
              ),
              const SizedBox(width: 6),
            ],
          ]),
          const SizedBox(height: 10),
          Expanded(child: _body(all == null, shown)),
        ],
      ),
    );
  }

  Widget _body(bool loading, List<Visit>? shown) {
    if (loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.4));
    }
    if (shown!.isEmpty) {
      return EmptyState(
        icon: Icons.assignment_outlined,
        title: _filter == _Filter.drafts ? 'No drafts' : 'No visits yet',
        message: _filter == _Filter.drafts
            ? 'Visits you start and leave unfinished show here.'
            : _admin
                ? 'No visits for this EO yet.'
                : 'Visits you submit will appear here, grouped by week.',
      );
    }

    // Count per week in one pass. (The old way counted the whole list
    // again for every header: fine for one EO's 50 visits, far too slow
    // for an admin's 10,000.)
    String weekKey(DateTime d) => '${Formatters.isoWeekYear(d)}-${Formatters.isoWeek(d)}';
    final perWeek = <String, int>{};
    for (final v in shown) {
      final k = weekKey(v.visitDate);
      perWeek[k] = (perWeek[k] ?? 0) + 1;
    }

    // Headers and cards as plain entries, built into widgets only as they
    // scroll into view (ListView.builder), not all 10,000 up front.
    final entries = <Object>[];
    String? lastWeek;
    for (final v in shown) {
      final k = weekKey(v.visitDate);
      if (k != lastWeek) {
        entries.add(_WeekEntry(v.visitDate, perWeek[k]!));
        lastWeek = k;
      }
      entries.add(v);
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 18),
      itemCount: entries.length,
      itemBuilder: (context, i) => switch (entries[i]) {
        final _WeekEntry w => _WeekHeader(w.day, w.count),
        final Visit v => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _VisitCard(visit: v, showEo: _admin),
          ),
        _ => const SizedBox.shrink(),
      },
    );
  }
}

class _WeekEntry {
  const _WeekEntry(this.day, this.count);
  final DateTime day;
  final int count;
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? AppColors.ink : AppColors.white,
        shape: StadiumBorder(
            side: BorderSide(color: selected ? AppColors.ink : AppColors.inputBorder)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text(label,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? AppColors.white : AppColors.ink)),
          ),
        ),
      );
}

/// "This week · 16–21 Nov · 4 visits". FCL weeks run Monday to Saturday.
class _WeekHeader extends StatelessWidget {
  const _WeekHeader(this.day, this.count);
  final DateTime day;
  final int count;

  static const _mon = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  @override
  Widget build(BuildContext context) {
    final d = DateTime(day.year, day.month, day.day);
    final monday = d.subtract(Duration(days: d.weekday - 1));
    final saturday = monday.add(const Duration(days: 5));
    final range = monday.month == saturday.month
        ? '${monday.day}–${saturday.day} ${_mon[saturday.month - 1]}'
        : '${monday.day} ${_mon[monday.month - 1]}–${saturday.day} ${_mon[saturday.month - 1]}';

    final now = DateTime.now();
    final sameWeek = Formatters.isoWeek(now) == Formatters.isoWeek(day) &&
        Formatters.isoWeekYear(now) == Formatters.isoWeekYear(day);
    // Older weeks carry the year once there are visits from last year.
    final title = sameWeek
        ? 'This week'
        : Formatters.isoWeekYear(day) == Formatters.isoWeekYear(now)
            ? 'Week ${Formatters.isoWeek(day)}'
            : 'Week ${Formatters.isoWeek(day)}, ${Formatters.isoWeekYear(day)}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
      child: Row(children: [
        Text(title,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.ink)),
        Text('  ·  $range',
            style: const TextStyle(fontSize: 12, color: AppColors.muted)),
        const Spacer(),
        Text('$count ${count == 1 ? 'visit' : 'visits'}',
            style: const TextStyle(fontSize: 12, color: AppColors.muted)),
      ]),
    );
  }
}

class _VisitCard extends StatelessWidget {
  const _VisitCard({required this.visit, this.showEo = false});
  final Visit visit;

  /// Admins: a second grey line naming who made the visit.
  final bool showEo;

  /// Kept lean on purpose (17 Nov, Ryan): name, place and date, score on
  /// the right. Status only shows when it needs the EO's attention: a
  /// draft says so in amber, and a visit still on the phone gets a small
  /// cloud. Submitted-and-synced, the normal case, shows nothing extra.
  @override
  Widget build(BuildContext context) {
    final v = visit;
    final place = [v.county, v.subcounty].whereType<String>().where((s) => s.isNotEmpty);
    final pct = v.isDraft ? null : v.score.pct;
    // Imported paper visits were never scored: "Paper" says why there's
    // no number, where a bare "—" would look like something failed.
    // (Read from the raw document: the Visit model has no source field,
    // and this is the one place that needs it.)
    final legacy = v.data['source'] == 'legacy';

    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        // Drafts open straight into the sections to carry on; submitted
        // visits open the visit page.
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => v.isDraft
                ? VisitHubScreen(visitId: v.id)
                : VisitDetailScreen(visitId: v.id))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(v.farmerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.ink)),
                const SizedBox(height: 3),
                Text(
                  [...place, Formatters.date(v.visitDate)].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
                if (showEo && v.eoName.isNotEmpty)
                  Text(
                    v.eoName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: AppColors.muted),
                  ),
              ]),
            ),
            const SizedBox(width: 10),
            if (v.isDraft)
              Text('Draft · ${v.startedCount}/${VisitSection.values.length}',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.amberText))
            else ...[
              if (v.hasPendingWrites)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Tooltip(
                    message: 'Waiting to sync',
                    child: Icon(Icons.cloud_upload_outlined,
                        size: 16, color: AppColors.amber),
                  ),
                ),
              if (legacy && pct == null)
                const Text('Old App',
                    style: TextStyle(fontSize: 12, color: AppColors.muted))
              else
                Text(pct == null ? '—' : '$pct%',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.ink)),
            ],
          ]),
        ),
      ),
    );
  }
}