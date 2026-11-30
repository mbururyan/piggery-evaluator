import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/farmer.dart';
import '../models/visit.dart';
import 'farmer_service.dart';
import 'visit_service.dart';

/// Someone with an account: an EO or an admin. For the EO filter and for
/// putting a name on a visit or a farmer.
class Person {
  const Person({
    required this.uid,
    required this.name,
    required this.username,
    required this.role,
    required this.active,
  });

  final String uid;
  final String name;
  final String username;
  final String role;
  final bool active;

  bool get isAdmin => role == 'admin';
}

/// The department-wide data an admin's screens share (26 Nov): every
/// farmer, every visit since the start of last year, everyone with an
/// account, and the one EO filter they all follow.
///
/// One listener per collection for the whole session, started at sign-in
/// for admins only, so Visits, Due for a visit, Analytics and Projections
/// never each open their own copy of ~10,000 visits. EOs never start it.
class AdminData {
  AdminData._();
  static final instance = AdminData._();

  /// Null until the first load lands.
  final farmers = ValueNotifier<List<Farmer>?>(null);
  final visits = ValueNotifier<List<Visit>?>(null);

  /// Active accounts, admins included (admins can do visits too), A–Z.
  final people = ValueNotifier<List<Person>>(const []);

  /// The EO every admin screen is narrowed to; null = all EOs. Shared on
  /// purpose: pick Joseph on Visits and Due for a visit is already his.
  final eoFilter = ValueNotifier<String?>(null);

  final _subs = <StreamSubscription<dynamic>>[];

  /// How far back visits are loaded: 1 Jan of last year, so "this year
  /// vs last year" always has both years, and the 2025 import is in.
  static DateTime historyStart(DateTime now) => DateTime(now.year - 1, 1, 1);

  bool get isRunning => _subs.isNotEmpty;

  void start() {
    if (isRunning) return;
    // onError swallowed on purpose: offline, the cache answers instead,
    // and a listener error must not take the whole app down.
    _subs.add(FarmerService.instance.allFarmers().listen(
          (f) => farmers.value = f,
          onError: (_) {},
        ));
    _subs.add(VisitService.instance
        .allVisits(since: historyStart(DateTime.now()))
        .listen((v) => visits.value = v, onError: (_) {}));
    _subs.add(FirebaseFirestore.instance.collection('users').snapshots().listen((s) {
      final list = [
        for (final d in s.docs)
          Person(
            uid: d.id,
            name: d.data()['full_name'] as String? ?? '',
            username: d.data()['username'] as String? ?? '',
            role: d.data()['role'] as String? ?? 'eo',
            active: d.data()['active'] as bool? ?? true,
          ),
      ].where((p) => p.active && p.name.isNotEmpty).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      people.value = list;
    }, onError: (_) {}));
  }

  void stop() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    farmers.value = null;
    visits.value = null;
    people.value = const [];
    eoFilter.value = null;
  }

  /// "Joseph Kimani", or "All EOs" for no filter.
  String labelFor(String? uid) {
    if (uid == null) return 'All EOs';
    for (final p in people.value) {
      if (p.uid == uid) return p.name;
    }
    return 'Unknown account';
  }
}