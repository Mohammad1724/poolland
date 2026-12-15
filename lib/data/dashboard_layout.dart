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
  cash('cash');

  const DashboardSection(this.id);
  final String id;

  static DashboardSection? byId(String id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Budgets are personal categories; receivables/payables and the cash
  /// balance are business figures. Offering them on the other scope would
  /// show numbers that do not belong to that side.
  bool availableIn(TxnScope scope) => switch (this) {
    DashboardSection.budgets => scope == TxnScope.personal,
    DashboardSection.receivables ||
    DashboardSection.cash => scope == TxnScope.business,
    _ => true,
  };
}

/// Order + visibility of the dashboard sections for one scope.
///
/// Encoded as `v2:order,ids|visible,ids` in settings: one string,
/// trivially backed up and restored with the rest of [AppSettings], and
/// tolerant of unknown ids from a newer version (dropped) and missing
/// ids from an older one (appended hidden, so an upgrade never
/// reshuffles a layout the user arranged). The full order is stored
/// separately from visibility because hidden and shown sections
/// interleave; the legacy `visible|hidden` form is still parsed.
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

  /// Quiet by default: cash profit, month-end forecast, upcoming.
  static DashboardLayout defaults(TxnScope scope) => DashboardLayout(
    order: available(scope),
    visible: const {
      DashboardSection.profit,
      DashboardSection.forecast,
      DashboardSection.upcoming,
    },
  );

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

    if (encoded.startsWith('v2:')) {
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
    // Legacy `visible|hidden`: shown first, then hidden.
    final shown = read(parts.first);
    final hidden = parts.length > 1 ? read(parts[1]) : <DashboardSection>[];
    final order = <DashboardSection>[...shown];
    for (final s in hidden) {
      if (!order.contains(s)) order.add(s);
    }
    // Sections the stored string predates join at the end, hidden.
    for (final s in available(scope)) {
      if (!order.contains(s)) order.add(s);
    }
    return DashboardLayout(order: order, visible: shown.toSet());
  }

  String encode() {
    final all = order.map((s) => s.id).join(',');
    final shown = order.where(visible.contains).map((s) => s.id).join(',');
    return 'v2:$all|$shown';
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
