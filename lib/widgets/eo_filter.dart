import 'package:flutter/material.dart';

import '../services/admin_data.dart';
import '../theme/app_theme.dart';

/// "All EOs ▾" at the top of admin screens. One filter shared by every
/// admin screen (AdminData.eoFilter): pick an EO here and Visits, Due for
/// a visit, Analytics and Projections all narrow to them together.
class EoFilterChip extends StatelessWidget {
  const EoFilterChip({super.key});

  @override
  Widget build(BuildContext context) {
    final data = AdminData.instance;
    return ValueListenableBuilder<String?>(
      valueListenable: data.eoFilter,
      builder: (context, eo, _) => ValueListenableBuilder<List<Person>>(
        // Also rebuilt when names arrive, so it never sticks on "Unknown".
        valueListenable: data.people,
        builder: (context, _, __) {
          final narrowed = eo != null;
          return Material(
            color: narrowed ? AppColors.redTint : AppColors.white,
            shape: StadiumBorder(
                side: BorderSide(color: narrowed ? AppColors.red : AppColors.inputBorder)),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () => _pick(context),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.person_outline,
                      size: 16, color: narrowed ? AppColors.redDark : AppColors.muted),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      data.labelFor(eo),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: narrowed ? AppColors.redDark : AppColors.ink),
                    ),
                  ),
                  Icon(Icons.arrow_drop_down,
                      size: 20, color: narrowed ? AppColors.redDark : AppColors.muted),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final data = AdminData.instance;
    // A sheet rather than a dropdown: ten-plus names read better as a
    // list you can scroll, and each gets a full-width tap target.
    final picked = await showModalBottomSheet<_Pick>(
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
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                child: Text('Show',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              _option(sheet, null, 'All EOs', null, data.eoFilter.value == null),
              const Divider(height: 1, color: AppColors.line),
              for (final p in data.people.value)
                _option(sheet, p.uid, p.name, p.isAdmin ? 'Admin' : '@${p.username}',
                    data.eoFilter.value == p.uid),
            ],
          ),
        ),
      ),
    );
    if (picked != null) data.eoFilter.value = picked.uid;
  }

  Widget _option(BuildContext sheet, String? uid, String name, String? sub, bool selected) =>
      ListTile(
        dense: true,
        title: Text(name,
            style: TextStyle(
                fontSize: 14, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
        subtitle: sub == null
            ? null
            : Text(sub, style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
        trailing: selected ? const Icon(Icons.check, size: 18, color: AppColors.red) : null,
        onTap: () => Navigator.of(sheet).pop(_Pick(uid)),
      );
}

/// Wraps the choice so "All EOs" (a null uid) can be told apart from the
/// sheet being dismissed (a null result).
class _Pick {
  const _Pick(this.uid);
  final String? uid;
}