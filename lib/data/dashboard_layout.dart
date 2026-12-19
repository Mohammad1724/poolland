import 'models.dart';

/// Stable ids for the reorderable dashboard sections. The id strings are
/// persisted in settings, so they must never be renamed — only appended to.
enum DashboardSection {
  profit('profit'),
  forecast('forecast'),
  upcoming('upcoming'),
  breakdown('breakdown'),
  budgets('budgets'),
  trend('trend'),
  recent('recent'),
  receivables('receivables'),
  cash('cash'),
  pending('pending'),
  customers('customers');

  const DashboardSection(this.id);
  final String id;

  static DashboardSection? byId(String id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Scope-bound sections: budgets belong to the personal dashboard;
  /// customer counts, receivables/payables and the cash balance are
  /// business figures. Offering them on the other scope would show
  /// numbers that do not belong to that side. The bank-SMS queue
  /// ([pending]) is deliberately available in both scopes: the queue
  /// itself is unscoped (personal/business is chosen during review),
  /// and Mohammadreza asked for «پیامک بانکی» in dashboard
  /// personalization because the Settings entry is hard to find. It
  /// stays shown by default on personal and hidden by default on
  /// business; a saved business layout from before this change simply
  /// gains it appended hidden (see [DashboardLayout.parse]).
  bool availableIn(TxnScope scope) => switch (this) {
    DashboardSection.budgets => scope == TxnScope.personal,
    DashboardSection.receivables ||
    DashboardSection.cash ||
    DashboardSection.customers => scope == TxnScope.business,
    _ => true,
  };
}

/// Order + visibility of the dashboard sections for one scope.
///
/// Encoded as `v4:order,ids|visible,ids` in settings: one string,
/// trivially backed up and restored with the rest of [AppSettings], and
/// tolerant of unknown ids from a newer version (dropped) and missing
/// ids from an older one (appended hidden). The full order is stored
/// separately from visibility because hidden and shown sections
/// interleave.
///
/// Layouts encoded before the current dashboard spec (legacy
/// `visible|hidden`, `v2:`, and `v3:`) deliberately reset once to
/// [defaults]: Mohammadreza specified the exact personal/business
/// dashboards, and a saved arrangement from the previous build still
/// showed «تفکیک دسته‌ها» on his personal dashboard. Anything he
/// arranges afterwards is written as `v4:` and is never reset again.
class DashboardLayout {
  const DashboardLayout({required this.order, required this.visible});

  /// Every section available in the scope, in display order.
  final List<DashboardSection> order;

  /// The subset of [order] currently shown.
  final Set<DashboardSection> visible;

  List<DashboardSection> get shown =>
      order.where(visible.contains).toList(growable: false);

  static List<DashboardSection> available(TxnScope scope) =>
      DashboardSection.values.where((s) => s.availableIn(scope)).toList();

  /// The exact dashboards Mohammadreza specified on 2026-12-15.
  /// Personal: income/expense chart, bank SMS, recent
  /// transactions. Business: income/expense chart, then the customer
  /// counts card. Every older optional section stays available in
  /// Customize, after the specified ones and hidden.
  static DashboardLayout defaults(TxnScope scope) {
    final shown = scope == TxnScope.personal
        ? const [
            DashboardSection.trend,
            DashboardSection.pending,
            DashboardSection.recent,
          ]
        : const [DashboardSection.trend, DashboardSection.customers];
    return DashboardLayout(
      order: [
        ...shown,
        for (final section in available(scope))
          if (!shown.contains(section)) section,
      ],
      visible: shown.toSet(),
    );
  }

  static DashboardLayout parse(String? encoded, TxnScope scope) {
    final fallback = defaults(scope);
    if (encoded == null || encoded.trim().isEmpty) return fallback;
    final parts = encoded.split('|');
    List<DashboardSection> read(String raw) {
      final seen = <DashboardSection>{};
      final out = <DashboardSection>[];
      for (final id in raw.split(',')) {
        final section = DashboardSection.byId(id.trim());
        if (section == null || !section.availableIn(scope)) continue;
        if (seen.add(section)) out.add(section);
      }
      return out;
    }

    // One-time migration to the specified dashboard (see class doc):
    // anything that is not a v4 layout predates the current spec.
    if (!encoded.startsWith('v4:')) return fallback;
    final order = read(parts.first.substring(3));
    final shown = parts.length > 1 ? read(parts[1]) : <DashboardSection>[];
    for (final s in available(scope)) {
      if (!order.contains(s)) order.add(s);
    }
    return DashboardLayout(
      order: order,
      visible: shown.where(order.contains).toSet(),
    );
  }

  String encode() {
    final all = order.map((s) => s.id).join(',');
    final shown = order.where(visible.contains).map((s) => s.id).join(',');
    return 'v4:$all|$shown';
  }

  DashboardLayout copyWith({
    List<DashboardSection>? order,
    Set<DashboardSection>? visible,
  }) => DashboardLayout(
    order: order ?? this.order,
    visible: visible ?? this.visible,
  );

  DashboardLayout toggled(DashboardSection section, bool show) {
    final next = {...visible};
    if (show) {
      next.add(section);
    } else {
      next.remove(section);
    }
    return copyWith(visible: next);
  }

  /// ReorderableListView semantics: [newIndex] counts the slot before the
  /// dragged item is removed.
  DashboardLayout moved(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= order.length) return this;
    var target = newIndex;
    if (target > oldIndex) target -= 1;
    target = target.clamp(0, order.length - 1);
    if (target == oldIndex) return this;
    final next = [...order];
    next.insert(target, next.removeAt(oldIndex));
    return copyWith(order: next);
  }

  /// `onReorderItem` semantics: [newIndex] is the item's final position,
  /// already adjusted for its removal at [oldIndex]. [moved] expects the
  /// pre-removal slot (it subtracts one when moving down), so translate
  /// back instead of passing the index straight through.
  DashboardLayout movedTo(int oldIndex, int newIndex) =>
      moved(oldIndex, newIndex > oldIndex ? newIndex + 1 : newIndex);

  /// One-step move for the accessible up/down buttons.
  DashboardLayout shifted(DashboardSection section, int delta) {
    final index = order.indexOf(section);
    if (index < 0) return this;
    final target = index + delta;
    if (target < 0 || target >= order.length) return this;
    final next = [...order];
    next.removeAt(index);
    next.insert(target, section);
    return copyWith(order: next);
  }
}
