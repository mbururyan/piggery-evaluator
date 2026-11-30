import 'package:flutter/material.dart';

import '../../constants/visit_template.dart';
import '../../models/farmer.dart';
import '../../models/visit.dart';
import '../../services/admin_data.dart';
import '../../services/analytics.dart';
import '../../services/auth_service.dart';
import '../../services/due_visits.dart';
import '../../services/farmer_service.dart';
import '../../services/session_service.dart';
import '../../services/visit_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/charts.dart';
import '../../widgets/eo_filter.dart';
import '../../widgets/tab_header.dart';
import '../due_visits_screen.dart';
import '../farmer_detail_screen.dart';

/// The EO's own numbers (24 Nov, Ryan: their own only, no team figures).
/// An admin (26 Nov) sees every EO's, narrowed by the shared EO filter,
/// plus a "By EO" card comparing them when no EO is picked.
///
/// Two kinds of card, and each says which it is:
/// - follows the period pills: the four number cards, sub-counties,
///   farm scores, weak areas;
/// - always the last 8 weeks: visits by week, with the weeks inside the
///   selected period drawn darker;
/// - any date: top farms, herd by area (latest herd counts) and coverage
///   (who's due), because a herd or an overdue farmer doesn't belong to
///   a month.
///
/// Everything is worked out on the phone from the same cached streams
/// the Visits and Farmers tabs use, so it works offline and adds no reads.
class AnalyticsTab extends StatefulWidget {
  const AnalyticsTab({super.key});

  @override
  State<AnalyticsTab> createState() => _AnalyticsTabState();
}

class _AnalyticsTabState extends State<AnalyticsTab> {
  final _admin = SessionService.instance.profile.isAdmin;
  final _me = AuthService.instance.currentUser?.uid ?? '';

  // Made once: a new stream per rebuild would re-subscribe and flash the
  // spinner every time a pill is tapped. Admins don't use them: their
  // data comes from AdminData, shared with the other admin screens.
  late final Stream<List<Visit>>? _visits = _admin ? null : VisitService.instance.myVisits();
  late final Stream<List<Farmer>>? _farmers =
      _admin ? null : FarmerService.instance.myFarmers();

  // Mondays open on last week (Ryan, 24 Nov): that's meeting day, and
  // this week has almost nothing in it yet. Every other day: this month.
  // Decided once, when the tab is first built after login.
  Period _period = DateTime.now().weekday == DateTime.monday
      ? Period.containing(PeriodKind.week, DateTime.now()).before
      : Period.containing(PeriodKind.month, DateTime.now());
  bool _bySows = false;

  // Sub-county first: most EOs work inside one or two counties, so the
  // county view is often a single bar.
  bool _bySubcounty = true;

  @override
  Widget build(BuildContext context) {
    if (!_admin) {
      return StreamBuilder<List<Visit>>(
        stream: _visits,
        builder: (context, vs) => StreamBuilder<List<Farmer>>(
          stream: _farmers,
          builder: (context, fs) => _content(vs.data, fs.data, registeredBy: _me),
        ),
      );
    }

    // Admins: rebuilt when the data, the EO filter or the names change.
    final data = AdminData.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([data.visits, data.farmers, data.eoFilter, data.people]),
      builder: (context, _) {
        final eo = data.eoFilter.value;
        final visits = data.visits.value
            ?.where((v) => eo == null || v.eoUid == eo)
            // Another EO's half-finished visit isn't a visit yet; the
            // admin's own drafts still get the "not submitted" note.
            .where((v) => !v.isDraft || v.eoUid == _me)
            .toList();
        final farmers = data.farmers.value
            ?.where((f) => eo == null || f.assignedEoUid == eo)
            .toList();
        return _content(visits, farmers, registeredBy: eo, allEos: eo == null);
      },
    );
  }

  /// [registeredBy]: whose registrations count as New farmers (null = anyone).
  /// [allEos]: an admin with no EO picked, which adds the By EO card.
  Widget _content(
    List<Visit>? visits,
    List<Farmer>? farmers, {
    required String? registeredBy,
    bool allEos = false,
  }) {
    final stats = (visits == null || farmers == null)
        ? null
        : EoStats.compute(
            visits: visits,
            farmers: farmers,
            registeredBy: registeredBy,
            period: _period,
            now: DateTime.now(),
          );

    return Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const TabHeader(title: 'Analytics'),
                if (_admin) ...[
                  const SizedBox(height: 6),
                  const Align(alignment: Alignment.centerLeft, child: EoFilterChip()),
                ],
                const SizedBox(height: 6),
                // One dropdown per kind of period (Ryan, 26 Nov). The one in
                // use is filled and shows the choice ("Week 47 ▾"); the
                // others show their kind. Scrolls sideways on narrow phones.
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final k in PeriodKind.values) ...[
                      _PeriodChip(
                        label: _period.kind == k ? _period.label(DateTime.now()) : k.label,
                        selected: _period.kind == k,
                        onTap: () => _pickPeriod(k),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ]),
                ),
                const SizedBox(height: 6),
                Text(stats?.rangeLabel ?? '',
                    style: const TextStyle(fontSize: 12, color: AppColors.muted)),
                const SizedBox(height: 10),
                Expanded(
                  child: stats == null
                      ? const Center(child: CircularProgressIndicator(strokeWidth: 2.4))
                      : _body(stats, farmers!, visits!, allEos: allEos),
                ),
              ],
            ),
          );
  }

  Widget _body(EoStats s, List<Farmer> farmers, List<Visit> visits, {required bool allEos}) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _numbers(s),
        if (s.drafts > 0) _draftsNote(s.drafts),
        const SizedBox(height: 10),
        // Right under the totals: the first thing a manager asks after
        // "how many?" is "by whom?".
        if (allEos) _byEo(s, visits),
        _Card(
          title: 'Farm visits by week',
          caption: 'Last ${EoStats.chartWeeks} weeks, by week number · darker = the period above',
          child: VBarChart(bars: [
            for (final b in s.buckets) BarDatum(b.label, b.count, highlight: b.current),
          ]),
        ),
        _topFarms(farmers),
        _herdByArea(farmers),
        _subcounties(s),
        _coverage(farmers.length),
        _scores(s),
        _weakAreas(s),
      ],
    );
  }

  // ── number cards ─────────────────────────────────────────────────────

  Widget _numbers(EoStats s) {
    final diff = s.visits - s.previousVisits;
    final delta = diff == 0
        ? ('Same as ${s.comparedTo.substring(3)}', AppColors.muted)
        // Up is green; down is plain grey, not orange: a quiet week
        // (leave, rain, a training day) isn't a problem to flag.
        : diff > 0
            ? ('▲ $diff ${s.comparedTo}', AppColors.green)
            : ('▼ ${-diff} ${s.comparedTo}', AppColors.muted);
    final rating = Rating.of(s.avgScore);

    return Column(children: [
      Row(children: [
        Expanded(child: _Number('Farm visits', '${s.visits}', delta.$1, delta.$2)),
        const SizedBox(width: 10),
        Expanded(
            child: _Number('New farmers', '${s.newFarmers}',
                _admin ? 'registered in the app' : 'registered by you', AppColors.muted)),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: _Number(
            'Avg pigs per farm',
            s.avgPigs == null ? '—' : '${s.avgPigs}',
            s.pigFarms == 0
                ? 'No farms counted'
                : 'across ${s.pigFarms} ${s.pigFarms == 1 ? 'farm' : 'farms'}',
            AppColors.muted,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _Number(
            'Average score',
            s.avgScore == null ? '—' : '${s.avgScore}%',
            rating?.label ?? 'No scored visits',
            rating == null ? AppColors.muted : _toneColor(rating.tone),
          ),
        ),
      ]),
    ]);
  }

  Widget _draftsNote(int n) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
            color: AppColors.amberTint, borderRadius: BorderRadius.circular(10)),
        child: Text(
          '$n ${n == 1 ? 'draft' : 'drafts'} not submitted yet: '
          '${n == 1 ? "it isn't" : "they aren't"} counted here.',
          style: const TextStyle(fontSize: 12, color: AppColors.amberText),
        ),
      );

  /// The list behind one dropdown, newest first, in a sheet: up to 52
  /// weeks is too long for a menu, and a sheet scrolls and has room for
  /// the dates beside each choice.
  Future<void> _pickPeriod(PeriodKind kind) async {
    final now = DateTime.now();
    final options = Period.options(kind, now);
    final picked = await showModalBottomSheet<Period>(
      context: context,
      backgroundColor: AppColors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text(kind.label,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              for (final o in options)
                ListTile(
                  dense: true,
                  title: Text(o.label(now),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: o == _period ? FontWeight.w600 : FontWeight.w400)),
                  subtitle: Text(
                    EoStats.rangeText(o, now),
                    style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
                  ),
                  trailing: o == _period
                      ? const Icon(Icons.check, size: 18, color: AppColors.red)
                      : null,
                  onTap: () => Navigator.of(sheet).pop(o),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) setState(() => _period = picked);
  }

  // ── by EO (admins, all EOs) ──────────────────────────────────────────

  Widget _byEo(EoStats s, List<Visit> visits) {
    final eos = [
      for (final p in AdminData.instance.people.value)
        if (!p.isAdmin) (p.uid, p.name),
    ];
    final rows = EoStats.byEo(visits, s.range, eos: eos);
    const head = TextStyle(fontSize: 11, color: AppColors.muted);
    return _Card(
      title: 'By EO',
      caption: 'Tap an EO to see only their numbers',
      child: Column(children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 4),
          child: Row(children: [
            Expanded(child: Text('EO', style: head)),
            SizedBox(width: 52, child: Text('Visits', textAlign: TextAlign.right, style: head)),
            SizedBox(width: 52, child: Text('Farms', textAlign: TextAlign.right, style: head)),
            SizedBox(width: 52, child: Text('Score', textAlign: TextAlign.right, style: head)),
          ]),
        ),
        const Divider(height: 1, color: AppColors.line),
        for (final r in rows)
          InkWell(
            // Narrows every admin screen to this EO, the same as the chip.
            onTap: () => AdminData.instance.eoFilter.value = r.uid,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                Expanded(
                  child: Text(r.name.isEmpty ? 'Unknown' : r.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.ink)),
                ),
                SizedBox(
                  width: 52,
                  child: Text('${r.visits}',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          // A zero in orange: no visits all period is the
                          // one thing on this card that needs a word.
                          color: r.visits == 0 ? AppColors.alert : AppColors.ink)),
                ),
                SizedBox(
                  width: 52,
                  child: Text('${r.farms.length}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.ink)),
                ),
                SizedBox(
                  width: 52,
                  child: Text(r.avgScore == null ? '—' : '${r.avgScore}%',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          fontSize: 12.5,
                          color: Rating.of(r.avgScore) == null
                              ? AppColors.muted
                              : _toneColor(Rating.of(r.avgScore)!.tone))),
                ),
              ]),
            ),
          ),
      ]),
    );
  }

  // ── top farms ────────────────────────────────────────────────────────

  Widget _topFarms(List<Farmer> farmers) {
    final rows = EoStats.topFarms(farmers, bySows: _bySows);
    final top = rows.isEmpty ? 1 : rows.first.$2;
    return _Card(
      title: 'Top farms',
      caption: "Latest count on each farm, any date",
      action: Row(mainAxisSize: MainAxisSize.min, children: [
        _Pill(label: 'Pigs', small: true, selected: !_bySows,
            onTap: () => setState(() => _bySows = false)),
        const SizedBox(width: 4),
        _Pill(label: 'Sows', small: true, selected: _bySows,
            onTap: () => setState(() => _bySows = true)),
      ]),
      child: rows.isEmpty
          ? const _Empty('No herd counts yet. They come in with submitted visits.')
          : Column(children: [
              for (final (f, n) in rows)
                HBarRow(
                  label: f.name,
                  fraction: n / top,
                  value: '$n',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => FarmerDetailScreen(farmerId: f.id))),
                ),
            ]),
    );
  }

  // ── herd by area ─────────────────────────────────────────────────────

  Widget _herdByArea(List<Farmer> farmers) {
    final areas = EoStats.herdByArea(farmers, bySubcounty: _bySubcounty);
    // The rest are counted in a "+ N more" line underneath.
    final shown = areas
        .take(_bySubcounty ? EoStats.subcountyRows : EoStats.countyRows)
        .toList();
    final more = areas.length - shown.length;
    final word = _bySubcounty
        ? (more == 1 ? 'sub-county' : 'sub-counties')
        : (more == 1 ? 'county' : 'counties');
    return _Card(
      title: 'Herd by area',
      caption: 'Latest count on each farm, any date',
      action: Row(mainAxisSize: MainAxisSize.min, children: [
        _Pill(label: 'Sub-county', small: true, selected: _bySubcounty,
            onTap: () => setState(() => _bySubcounty = true)),
        const SizedBox(width: 4),
        _Pill(label: 'County', small: true, selected: !_bySubcounty,
            onTap: () => setState(() => _bySubcounty = false)),
      ]),
      child: shown.isEmpty
          ? const _Empty('No herd counts yet. They come in with submitted visits.')
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Row(children: [
                _Key('Pigs (whole herd)', AppColors.red),
                SizedBox(width: 14),
                _Key('Sows', Color(0xFFE7A3AE)),
              ]),
              const SizedBox(height: 4),
              for (final a in shown)
                PairBarRow(
                  label: a.name,
                  sub: '${a.farms} ${a.farms == 1 ? 'farm' : 'farms'}',
                  first: a.pigs,
                  second: a.sows,
                  max: shown.first.pigs,
                ),
              if (more > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('+ $more more $word',
                      style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
                ),
            ]),
    );
  }

  // ── sub-counties ─────────────────────────────────────────────────────

  /// Brand reds and greys for places: green, amber and orange are kept
  /// for good / so-so / bad, and a sub-county is none of those.
  static const _placeColours = [
    AppColors.red,
    Color(0xFFE7A3AE),
    AppColors.redDark,
    AppColors.muted,
    AppColors.inputBorder,
  ];

  Widget _subcounties(EoStats s) {
    // Four biggest, the rest folded into "Other" so the ring stays legible.
    final top = s.subcounties.take(4).toList();
    final rest = s.subcounties.skip(4).fold<int>(0, (n, e) => n + e.$2);
    final segs = [
      for (var i = 0; i < top.length; i++)
        DonutSegment(top[i].$1, top[i].$2, _placeColours[i]),
      if (rest > 0) DonutSegment('Other', rest, _placeColours[4]),
    ];
    return _Card(
      title: 'Visits by sub-county',
      child: s.visits == 0
          ? const _Empty('No visits in this period.')
          : _DonutRow(
              segments: segs,
              big: '${s.subcounties.length}',
              small: s.subcounties.length == 1 ? 'sub-county' : 'sub-counties',
            ),
    );
  }

  // ── coverage ─────────────────────────────────────────────────────────

  Widget _coverage(int total) {
    return ValueListenableBuilder<DueVisits?>(
      // The same numbers as the drawer's "Due for a visit" and the dot
      // on ☰, so the three can never disagree.
      valueListenable: DueVisitsService.instance.due,
      builder: (context, due, _) {
        if (due == null) return const SizedBox.shrink();
        final overdue = due.overdue.length;
        final never = due.never.length;
        // Clamped: the two streams can land a moment apart, and a farmer
        // registered in between would briefly make this negative.
        final recent = (total - overdue - never).clamp(0, total);
        final pct = total == 0 ? 0 : (100 * recent / total).round();
        return _Card(
          title: 'Farm coverage',
          caption: 'All your farmers, any date · recent = last ${due.months} months',
          child: Column(children: [
            _DonutRow(
              segments: [
                DonutSegment('Seen recently', recent, AppColors.green),
                DonutSegment('Overdue', overdue, AppColors.alert),
                DonutSegment('No visit on record', never, AppColors.inputBorder),
              ],
              big: '$pct%',
              small: 'seen',
            ),
            if (overdue > 0)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const DueVisitsScreen())),
                  child: const Text("See who's due",
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              ),
          ]),
        );
      },
    );
  }

  // ── scores ───────────────────────────────────────────────────────────

  Widget _scores(EoStats s) {
    final scored = s.ratings.values.fold<int>(0, (a, b) => a + b);
    return _Card(
      title: 'Farm scores',
      child: scored == 0
          ? const _Empty('No scored visits in this period.')
          : _DonutRow(
              segments: [
                DonutSegment('Excellent (85+)', s.ratings[Rating.excellent]!, AppColors.green),
                // A lighter green: Good is good, just not as good.
                DonutSegment('Good (70–84)', s.ratings[Rating.good]!, const Color(0xFF7DB592)),
                DonutSegment('Fair (50–69)', s.ratings[Rating.fair]!, AppColors.amber),
                DonutSegment('Poor (<50)', s.ratings[Rating.poor]!, AppColors.alert),
              ],
              big: '${s.avgScore}%',
              small: 'average',
            ),
    );
  }

  // ── weak areas ───────────────────────────────────────────────────────

  Widget _weakAreas(EoStats s) {
    return _Card(
      title: 'Weak areas',
      caption: 'Good answers out of answered questions, weakest first',
      child: s.sections.isEmpty
          ? const _Empty('No scored answers in this period.')
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (sec, score) in s.sections)
                HBarRow(
                  label: sec.label,
                  fraction: score.pct! / 100,
                  value: '${score.pct}%',
                  color: _toneColor(score.tone),
                ),
              if (s.weakQuestions.isNotEmpty) ...[
                const Divider(height: 22, color: AppColors.line),
                const Text('Most often not good',
                    style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.ink)),
                const SizedBox(height: 4),
                for (final q in s.weakQuestions) _WeakRow(q),
              ],
            ]),
    );
  }
}

Color _toneColor(Tone t) => switch (t) {
      Tone.good => AppColors.green,
      Tone.warn => AppColors.amber,
      Tone.bad => AppColors.alert,
    };

// ── small pieces ─────────────────────────────────────────────────────────

/// Same look as the Visits tab's filter pills.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.small = false,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool small;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? AppColors.ink : AppColors.white,
        shape: StadiumBorder(
            side: BorderSide(color: selected ? AppColors.ink : AppColors.inputBorder)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: small ? 10 : 14, vertical: small ? 4 : 7),
            child: Text(label,
                style: TextStyle(
                    fontSize: small ? 11.5 : 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? AppColors.white : AppColors.ink)),
          ),
        ),
      );
}

/// One period dropdown: filled dark when it's the one in use.
class _PeriodChip extends StatelessWidget {
  const _PeriodChip({required this.label, required this.selected, required this.onTap});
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
            padding: const EdgeInsets.fromLTRB(13, 6, 7, 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(label,
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected ? AppColors.white : AppColors.ink)),
              Icon(Icons.arrow_drop_down,
                  size: 18, color: selected ? AppColors.white : AppColors.muted),
            ]),
          ),
        ),
      );
}

/// White card with a title row; every chart sits in one.
class _Card extends StatelessWidget {
  const _Card({
    required this.title,
    required this.child,
    this.trailing,
    this.caption,
    this.action,
  });
  final String title;
  final Widget child;

  /// Muted text at the right of the title ("14 total").
  final String? trailing;

  /// A muted line under the title: says when a card ignores the period.
  final String? caption;

  /// A widget at the right of the title (the Pigs / Sows pills).
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: AppShadows.card,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.ink)),
            ),
            if (trailing != null)
              Text(trailing!, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
            if (action != null) action!,
          ]),
          if (caption != null) ...[
            const SizedBox(height: 2),
            Text(caption!, style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
          ],
          const SizedBox(height: 10),
          child,
        ]),
      );
}

class _Number extends StatelessWidget {
  const _Number(this.label, this.value, this.sub, this.subColor);
  final String label;
  final String value;
  final String sub;
  final Color subColor;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: AppShadows.card,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
          const SizedBox(height: 2),
          Text(value,
              style: const TextStyle(
                  fontSize: 24, fontWeight: FontWeight.w700, color: AppColors.ink)),
          Text(sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: subColor)),
        ]),
      );
}

/// Donut on the left, its legend on the right.
class _DonutRow extends StatelessWidget {
  const _DonutRow({required this.segments, required this.big, required this.small});
  final List<DonutSegment> segments;
  final String big;
  final String small;

  @override
  Widget build(BuildContext context) => Row(children: [
        Donut(
          segments: segments,
          center: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(big,
                style: const TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.ink)),
            Text(small, style: const TextStyle(fontSize: 10.5, color: AppColors.muted)),
          ]),
        ),
        const SizedBox(width: 14),
        Expanded(child: DonutLegend(segments: segments)),
      ]);
}

class _WeakRow extends StatelessWidget {
  const _WeakRow(this.q);
  final WeakQuestion q;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: q.label, style: const TextStyle(color: AppColors.ink)),
                TextSpan(
                    text: '  ·  ${q.section.label}',
                    style: const TextStyle(color: AppColors.muted)),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 8),
          Text('${q.bad} of ${q.answered}',
              style: const TextStyle(
                  fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.alert)),
        ]),
      );
}

/// A colour dot and its name, for a chart's key.
class _Key extends StatelessWidget {
  const _Key(this.label, this.color);
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 5),
        Text(label, style: const TextStyle(fontSize: 11, color: AppColors.muted)),
      ]);
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Text(text, style: const TextStyle(fontSize: 12.5, color: AppColors.muted)),
      );
}