import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/haptics.dart';
import '../core/notifications/notify.dart';
import '../core/sms/sms_access.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'customers_page.dart';
import 'widgets/widgets.dart';
import 'gesture_tour.dart';
import 'dashboard_page.dart';
import 'design.dart';
import 'motion_kit.dart';
import 'forms/contact_edit_page.dart';
import 'forms/sell_subscription_page.dart';
import 'forms/transaction_edit_page.dart';
import 'reports_page.dart';
import 'settings_page.dart';
import 'transactions_page.dart';
import 'widgets/ledger_nav_bar.dart';

import '../core/localization.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _index = 0;

  /// Which way the last tab change went, so the incoming page slides in from
  /// the matching side (mirrored in RTL).
  bool _dirForward = true;

  // --- FAB speed dial (long-press) ---
  OverlayEntry? _dialEntry;
  final ValueNotifier<int> _dialHighlight = ValueNotifier<int>(-1);
  List<_DialItem> _dialItems = const [];
  Offset _dialOrigin = Offset.zero;
  Size _dialSize = Size.zero;

  /// Lets the dial fan out of the button's centre instead of the finger's,
  /// which on the wide extended FAB can sit ~30 px away from it.
  final GlobalKey _fabKey = GlobalKey();

  /// Tab indexes that have been opened at least once.
  ///
  /// Building all pages up front made the first frame do the work of
  /// several screens (lists, charts, and summaries). Only the tabs the user has
  /// actually opened are mounted now.
  final Set<int> _visited = {0};

  /// Whether the floating action button is currently on screen.
  ///
  /// A notifier rather than plain state: scrolling flips it many times a
  /// second, and only the button needs to rebuild, not the whole shell.
  final ValueNotifier<bool> _fabVisible = ValueNotifier<bool>(true);

  /// Accumulated scroll distance toward hiding/showing the FAB.
  /// Per-frame deltas alone missed slow scrolls (each frame moved
  /// less than the old threshold), so the extended button stayed
  /// over the rows; distance accumulates like the nav hysteresis.
  double _fabScrollAccum = 0;

  /// One controller per tab, created the first time that tab is built.
  ///
  /// They exist for a single gesture: tapping the tab that is already open
  /// scrolls its list back to the top, which is what people expect from a
  /// bottom bar (and saves a lot of flicking to get back to the top of a long
  /// list).
  final Map<int, ScrollController> _scrollControllers = {};

  // Unified Dashboard (with Personal first and Business second) is the home
  // destination; specialist tabs sit one tap away.
  static const _titles = [
    'Dashboard',
    'Customers',
    'Transactions',
    'Reports',
  ];

  /// The repository this shell keeps a handle on, so lifecycle callbacks and
  /// notification taps can be handled without rebuilding the whole shell.
  AppRepository? _repo;

  @override
  void dispose() {
    _closeDial();
    _dialHighlight.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _fabVisible.dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from the system settings or a permission dialog: the
    // granted state may have changed without us asking here.
    if (state == AppLifecycleState.resumed) {
      final repo = _repo;
      if (repo != null && repo.isReady) {
        unawaited(repo.refreshNotificationPermission().then<void>((_) {}));
      }
      // Bank-SMS notification taps are handled at app level as a
      // quick review sheet (see app.dart), never by pushing the
      // full SMS page over the dashboard.
    }
  }

  /// Returns the controller for a tab, creating it on first use so an unopened
  /// tab never allocates one.
  ScrollController _controllerFor(int index) =>
      _scrollControllers.putIfAbsent(index, ScrollController.new);

  @override
  void initState() {
    super.initState();
    _repo = context.read<AppRepository>();
    // First run after an update: teach the gestures once, with animation.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowGestureTour(context);
    });
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final repo = _repo!;
      if (!repo.isReady) await repo.init();
      if (mounted) _showDataSafetyNotices(repo);

      // Automatically post due recurring transactions (rent, internet, and so on).
      // Errors here must never prevent the app from starting.
      try {
        await repo.postDueRecurring();
      } catch (_) {
        // Ignore the error; the user can try again later.
      }

      // Schedule the daily reminder only when enabled by the user.
      await repo.scheduleDailyReminder();

      // Android 13+ gates notifications behind a runtime permission. Asking
      // again after a denial returns silently, so this is safe every launch.
      if (repo.settings.dailyReminder) {
        await reminder.requestPermission();
        await repo.refreshNotificationPermission();
      }

      // The Android receiver uses the same active bank rules as inbox sync.
      await smsAccess.syncArrivalRules(
        senderHints: repo.activeSmsRules
            .expand((rule) => rule.senderHints)
            .toList(),
        bodyHints: repo.activeSmsRules
            .expand((rule) => rule.bodyHints)
            .toList(),
      );
    });
  }

  /// Data-safety outcomes from startup, said out loud once: an
  /// interrupted restore/wipe rolled back, records that could not be
  /// read, old refunds awaiting review. All three also live in
  /// Settings under Backup and data, so this notice only has to point
  /// there — but none of them may pass silently.
  void _showDataSafetyNotices(AppRepository repo) {
    final lines = <String>[
      switch (repo.recoveredInterruptedOperation) {
        'restore' =>
          'An interrupted restore was rolled back. Your data is as it was before it started.'
              .tr,
        'wipe' =>
          'An interrupted erase was rolled back. Your data is as it was before it started.'
              .tr,
        'demo' =>
          'An interrupted sample-data load was rolled back. Your data is as it was before it started.'
              .tr,
        _ => '',
      },
      if (repo.quarantinedRecords.isNotEmpty)
        '{count} records could not be read and were skipped. They are kept on the device and included in exports.'
            .trArgs({'count': repo.quarantinedRecords.length}),
      if (repo.legacyRefundsToReview.isNotEmpty)
        '{count} old refunds need your review in Settings, under Backup and data.'
            .trArgs({'count': repo.legacyRefundsToReview.length}),
    ]..removeWhere((line) => line.isEmpty);
    if (lines.isEmpty) return;
    showSnack(
      context,
      lines.join('\n'),
      error: true,
      duration: const Duration(seconds: 10),
    );
  }

  void _goTo(int i) {
    Haptics.selection();
    // Never switch tabs from under an open speed dial.
    _closeDial();
    // Tapping the tab that is already open means "take me back to the top".
    if (i == _index) {
      _scrollToTop(i);
      return;
    }
    final forward = i > _index;
    setState(() {
      _index = i;
      _dirForward = forward;
      // Tabs are built the first time they are opened; from then on they stay
      // mounted, so their scroll position and filters survive switching.
      _visited.add(i);
      // A freshly opened tab may be scrolled to the top, so show the action
      // button again.
      _fabVisible.value = true;
      _fabScrollAccum = 0;
    });
  }

  /// Scrolls a tab back to the top, if that tab has a list and is mounted.
  void _scrollToTop(int i) {
    final controller = _scrollControllers[i];
    if (controller == null || !controller.hasClients) {
      // Nothing to scroll: the tab was never opened, or its list is shorter
      // than the screen. Bring the action button back either way.
      _fabVisible.value = true;
      _fabScrollAccum = 0;
      return;
    }
    final duration = Motion.adaptive(context, Motion.quick);
    if (duration == Duration.zero) {
      controller.jumpTo(0);
    } else {
      controller.animateTo(0, duration: duration, curve: Curves.easeOut);
    }
    _fabVisible.value = true;
    _fabScrollAccum = 0;
  }

  /// Hides the floating action button while scrolling down, shows it while
  /// scrolling up. Scroll notifications bubble up from whichever list is
  /// currently visible, so no page has to know about this.
  bool _handleScroll(ScrollNotification notification) {
    // Hiding a persistent action while a screen reader or switch-access user
    // explores the list makes that action difficult to discover and reach.
    if (MediaQuery.maybeOf(context)?.accessibleNavigation ?? false) {
      if (!_fabVisible.value) _fabVisible.value = true;
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      // Only vertical list scrolling hides the button; dragging a
      // horizontal chip row or a chart sideways must not touch it.
      if (notification.metrics.axis != Axis.vertical) return false;
      final delta = notification.scrollDelta ?? 0;
      if (delta == 0) return false;
      // Direction change restarts the accumulation.
      if ((_fabScrollAccum > 0) != (delta > 0)) _fabScrollAccum = 0;
      _fabScrollAccum += delta;
      if (_fabScrollAccum > 24 && _fabVisible.value) {
        _fabVisible.value = false;
        _fabScrollAccum = 0;
      } else if (_fabScrollAccum < -24 && !_fabVisible.value) {
        _fabVisible.value = true;
        _fabScrollAccum = 0;
      }
    }
    // Never absorb the notification: charts and nested lists still need it.
    return false;
  }

  Widget _buildFab() {
    if (_index == 1) {
      // Icon-only: the extended «مشتری جدید» pill covered a whole
      // customer row (name and balance) while floating over the list.
      return FloatingActionButton(
        key: const ValueKey('new_customer_fab'),
        tooltip: 'New customer'.tr,
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ContactEditPage()),
        ),
        child: const Icon(Icons.person_add_alt_1_rounded),
      );
    }
    return FloatingActionButton(
      onPressed: _quickAdd,
      tooltip: 'Quick add'.tr,
      child: const Icon(Icons.add_rounded),
    );
  }

  /// Opens the sale form filled in with the last sale's customer and plan, so
  /// selling the same thing again is two taps instead of filling a form.
  Future<void> _repeatLastSale() async {
    final repo = context.read<AppRepository>();
    Subscription? last;
    for (final s in repo.subscriptions) {
      if (last == null || s.createdAt.isAfter(last.createdAt)) last = s;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SellSubscriptionPage(
          contact: last == null ? null : repo.customerById(last.customerId),
          plan: last == null ? null : repo.planById(last.planId),
        ),
      ),
    );
  }

  Future<void> _quickAdd() async {
    final choice = await showLedgerSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SheetHandle(),
                  const SizedBox(height: 16),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'What would you like to do?'.tr,
                      style: const TextStyle(
                        fontSize: FontSizes.title,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'VPN business'.tr,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        fontWeight: FontWeight.w700,
                        color: SemanticColors.of(ctx).primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _menuTile(
                    ctx,
                    'Sell a subscription',
                    Icons.vpn_key_rounded,
                    'sale_sub',
                  ),
                  _menuTile(
                    ctx,
                    'Record income (no subscription)',
                    Icons.trending_up_rounded,
                    'income',
                  ),
                  _menuTile(
                    ctx,
                    'Receive from customer',
                    Icons.call_received_rounded,
                    'receive',
                  ),
                  _menuTile(
                    ctx,
                    'Record expense',
                    Icons.trending_down_rounded,
                    'expense',
                  ),
                  _menuTile(
                    ctx,
                    'Payment / refund',
                    Icons.call_made_rounded,
                    'refund',
                  ),
                  const Divider(height: 16),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      'Personal'.tr,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        fontWeight: FontWeight.w700,
                        color: SemanticColors.of(ctx).primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _menuTile(
                    ctx,
                    'Personal expense',
                    Icons.person_outline_rounded,
                    'p_expense',
                  ),
                  _menuTile(
                    ctx,
                    'Personal income',
                    Icons.savings_outlined,
                    'p_income',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    await _runChoice(choice);
  }

  /// Shared destination for the quick-add sheet and the FAB speed dial:
  /// every choice opens the matching form.
  Future<void> _runChoice(String choice) async {
    switch (choice) {
      case 'sale_sub':
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const SellSubscriptionPage()),
        );
        break;
      case 'income':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                const TransactionEditPage(initialKind: TxnKind.income),
          ),
        );
        break;
      case 'receive':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                const TransactionEditPage(initialKind: TxnKind.receive),
          ),
        );
        break;
      case 'expense':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                const TransactionEditPage(initialKind: TxnKind.expense),
          ),
        );
        break;
      case 'p_expense':
      case 'p_income':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => TransactionEditPage(
              initialKind: choice == 'p_expense'
                  ? TxnKind.expense
                  : TxnKind.income,
              initialScope: TxnScope.personal,
            ),
          ),
        );
        break;
      case 'new_customer':
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ContactEditPage()),
        );
        break;
      case 'refund':
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                const TransactionEditPage(initialKind: TxnKind.refund),
          ),
        );
        break;
    }
  }

  // ---------------- FAB speed dial ----------------

  List<_DialItem> _dialItemsFor() => switch (_index) {
    1 => [
      _DialItem(
        'new_customer',
        Icons.person_add_alt_1_rounded,
        'New customer',
        SemanticColors.of(context).info,
      ),
      _DialItem(
        'receive',
        Icons.call_received_rounded,
        'Receive from customer',
        SemanticColors.of(context).receivable,
      ),
      _DialItem(
        'expense',
        Icons.trending_down_rounded,
        'Record expense',
        SemanticColors.of(context).expense,
      ),
    ],
    2 => [
      _DialItem(
        'sale_sub',
        Icons.vpn_key_rounded,
        'Sell a subscription',
        SemanticColors.of(context).cash,
      ),
      _DialItem(
        'receive',
        Icons.call_received_rounded,
        'Receive from customer',
        SemanticColors.of(context).receivable,
      ),
      _DialItem(
        'expense',
        Icons.trending_down_rounded,
        'Record expense',
        SemanticColors.of(context).expense,
      ),
    ],
    _ => [
      _DialItem(
        'p_expense',
        Icons.person_outline_rounded,
        'Personal expense',
        SemanticColors.of(context).expense,
      ),
      _DialItem(
        'p_income',
        Icons.savings_outlined,
        'Personal income',
        SemanticColors.of(context).revenue,
      ),
      _DialItem(
        'income',
        Icons.trending_up_rounded,
        'Record income (no subscription)',
        SemanticColors.of(context).revenue,
      ),
      _DialItem(
        'receive',
        Icons.call_received_rounded,
        'Receive from customer',
        SemanticColors.of(context).receivable,
      ),
      _DialItem(
        'expense',
        Icons.trending_down_rounded,
        'Record expense',
        SemanticColors.of(context).expense,
      ),
      _DialItem(
        'sale_sub',
        Icons.vpn_key_rounded,
        'Sell a subscription',
        SemanticColors.of(context).cash,
      ),
    ],
  };

  /// How close the finger has to be to a dial slot to light it up.
  static const double _dialPickRadius = 58;

  void _onFabLongPressStart(LongPressStartDetails d) {
    final items = _dialItemsFor();
    if (items.isEmpty) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    // A second long press (a second finger, or one that never released) must
    // not stack a new entry on top of the open one: `_dialEntry` would be
    // overwritten and the previous entry could never be removed again.
    _closeDial();
    Haptics.confirm();
    _dialItems = items;
    _dialOrigin = _fabCenter() ?? d.globalPosition;
    _dialSize = MediaQuery.sizeOf(context);
    _dialHighlight.value = -1;
    _dialEntry = OverlayEntry(
      builder: (_) => _SpeedDialLayer(
        origin: _dialOrigin,
        size: _dialSize,
        items: _dialItems,
        highlight: _dialHighlight,
        onBarrier: _closeDial,
        onPick: (i) {
          final value = _dialItems[i].value;
          _closeDial();
          if (mounted) _runChoice(value);
        },
      ),
    );
    overlay.insert(_dialEntry!);
  }

  /// The action button's centre in global coordinates, or null before it has
  /// been laid out (the caller then falls back to the finger position).
  Offset? _fabCenter() {
    final box = _fabKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      return box.localToGlobal(box.size.center(Offset.zero));
    }
    return null;
  }

  void _onFabLongPressMove(LongPressMoveUpdateDetails d) {
    if (_dialEntry == null) return;
    // The *nearest* slot inside the radius wins. Taking the first match used to
    // stick on the wrong item once the screen got small enough for two slots to
    // overlap the radius, because the old fan clamped its slots to the screen
    // edges.
    final layout = _DialLayout.of(
      origin: _dialOrigin,
      size: _dialSize,
      count: _dialItems.length,
    );
    var hit = -1;
    var best = _dialPickRadius;
    for (var i = 0; i < _dialItems.length; i++) {
      final slot = layout.slot(i, _dialItems.length);
      final distance = (slot - d.globalPosition).distance;
      if (distance < best) {
        best = distance;
        hit = i;
      }
    }
    if (hit != _dialHighlight.value) {
      _dialHighlight.value = hit;
      if (hit >= 0) Haptics.selection();
    }
  }

  void _onFabLongPressEnd(LongPressEndDetails d) {
    final hi = _dialHighlight.value;
    final items = _dialItems;
    _closeDial();
    if (hi >= 0 && hi < items.length && mounted) {
      _runChoice(items[hi].value);
    }
  }

  void _closeDial() {
    _dialEntry?.remove();
    _dialEntry = null;
    _dialHighlight.value = -1;
  }

  Widget _menuTile(
    BuildContext ctx,
    String title,
    IconData icon,
    String value,
  ) => Material(
    color: Colors.transparent,
    child: ListTile(
      leading: Container(
        padding: const EdgeInsets.all(9),
        decoration: BoxDecoration(
          color: Theme.of(ctx).colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, size: 18, color: SemanticColors.of(ctx).primary),
      ),
      title: Text(title.tr),
      trailing: const Icon(Icons.chevron_right_rounded, size: 18),
      onTap: () => Navigator.pop(ctx, value),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // Only readiness is needed here; watching the whole repository would
    // rebuild the shell (and therefore every open tab) on each data change.
    final isReady = context.select<AppRepository, bool>((r) => r.isReady);
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 840;
    final isExtended = width >= 1120;
    final pages = <Widget>[
      DashboardPage(onNavigate: _goTo, controller: _controllerFor(0)),
      CustomersPage(controller: _controllerFor(1)),
      TransactionsPage(controller: _controllerFor(2)),
      ReportsPage(controller: _controllerFor(3)),
    ];
    final content = !isReady
        ? const Center(child: CircularProgressIndicator())
        : RepaintBoundary(
            child: IndexedStack(
              index: _index,
              children: [
                for (var i = 0; i < pages.length; i++)
                  if (_visited.contains(i))
                    _TabPane(
                      active: _index == i,
                      forward: _dirForward,
                      child: pages[i],
                    )
                  else
                    const SizedBox.shrink(),
              ],
            ),
          );

    return PopScope<Object?>(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _index != 0) {
          setState(() {
            _index = 0;
            _dirForward = false;
          });
        }
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          // Compact header: 48dp keeps the gear target, removes the
          // dead space above the dashboard month row.
          toolbarHeight: 48,
          title: Text(_titles[_index].tr),
          actions: [
            // Repeating a sale lives on Customers now that the
            // subscriptions tab is gone; customer filters cover expiry.
            if (_index == 1)
              IconButton(
                tooltip: 'Repeat last sale'.tr,
                icon: const Icon(Icons.replay_rounded),
                onPressed: _repeatLastSale,
              ),
            IconButton(
              tooltip: 'Settings'.tr,
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsPage()),
              ),
            ),
          ],
        ),
        body: NotificationListener<ScrollNotification>(
          onNotification: _handleScroll,
          child: isWide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _index,
                      onDestinationSelected: _goTo,
                      labelType: isExtended
                          ? null
                          : NavigationRailLabelType.all,
                      extended: isExtended,
                      destinations: [
                        NavigationRailDestination(
                          icon: const Icon(Icons.dashboard_outlined),
                          selectedIcon: const Icon(Icons.dashboard_rounded),
                          label: Text('Dashboard'.tr),
                        ),
                        NavigationRailDestination(
                          icon: const Icon(Icons.people_outline_rounded),
                          selectedIcon: const Icon(Icons.people_rounded),
                          label: Text('Customers'.tr),
                        ),
                        NavigationRailDestination(
                          icon: const Icon(Icons.receipt_long_outlined),
                          selectedIcon: const Icon(Icons.receipt_long_rounded),
                          label: Text('Transactions'.tr),
                        ),
                        NavigationRailDestination(
                          icon: const Icon(Icons.insights_outlined),
                          selectedIcon: const Icon(Icons.insights_rounded),
                          label: Text('Reports'.tr),
                        ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1180),
                          child: content,
                        ),
                      ),
                    ),
                  ],
                )
              : content,
        ),
        floatingActionButton: !isReady
            ? null
            // Slides out of the way while the user scrolls down a list and
            // comes back on the first upward scroll or a tab change, so it
            // stops covering the last rows of long pages.
            : ValueListenableBuilder<bool>(
                valueListenable: _fabVisible,
                builder: (context, visible, _) {
                  final accessibleNavigation =
                      MediaQuery.maybeOf(context)?.accessibleNavigation ??
                      false;
                  return AnimatedSlide(
                    offset: visible || accessibleNavigation
                        ? Offset.zero
                        : const Offset(0, 4),
                    duration: Motion.adaptive(context, Motion.quick),
                    curve: Curves.easeOut,
                    // It collects itself into a smaller circle on the way out
                    // instead of just leaving the screen.
                    child: AnimatedScale(
                      scale: visible || accessibleNavigation ? 1 : 0.62,
                      duration: Motion.adaptive(context, Motion.quick),
                      curve: Curves.easeOut,
                      // Long-press fans out the speed dial: hold, drag to an
                      // item, release to run it. The dial swallows every other
                      // touch while it is up (a second finger can tap an item
                      // or the dim backdrop directly), and the finger that
                      // opened it is the one that picks.
                      child: IgnorePointer(
                        ignoring: !(visible || accessibleNavigation),
                        child: GestureDetector(
                          key: _fabKey,
                          onLongPressStart: _onFabLongPressStart,
                          onLongPressMoveUpdate: _onFabLongPressMove,
                          onLongPressEnd: _onFabLongPressEnd,
                          child: _buildFab(),
                        ),
                      ),
                    ),
                  );
                },
              ),
        bottomNavigationBar: isWide
            ? null
            // Floating solid pill (MRM-PG pattern): solid accent on the
            // selected destination, elastic stretch between cells, RTL
            // mirrored, never hides on scroll.
            : LedgerNavBar(
                index: _index,
                onDestinationSelected: _goTo,
                destinations: [
                  LedgerNavDestination(
                    icon: Icons.dashboard_outlined,
                    selectedIcon: Icons.dashboard_rounded,
                    label: 'Dashboard'.tr,
                  ),
                  LedgerNavDestination(
                    icon: Icons.people_outline_rounded,
                    selectedIcon: Icons.people_rounded,
                    label: 'Customers'.tr,
                  ),
                  LedgerNavDestination(
                    icon: Icons.receipt_long_outlined,
                    selectedIcon: Icons.receipt_long_rounded,
                    label: 'Transactions'.tr,
                  ),
                  LedgerNavDestination(
                    icon: Icons.insights_outlined,
                    selectedIcon: Icons.insights_rounded,
                    label: 'Reports'.tr,
                  ),
                ],
              ),
      ),
    );
  }
}

/// Direction-aware entrance for tab content.
///
/// When a tab becomes active its page slides in ~10 logical pixels from the
/// side the selection moved from (mirrored in RTL) and fades up. The first
/// tab shows instantly — the cold start never animates. Inactive panes are
/// left alone; the IndexedStack does not paint them anyway.
class _TabPane extends StatefulWidget {
  const _TabPane({
    required this.active,
    required this.forward,
    required this.child,
  });

  final bool active;
  final bool forward;
  final Widget child;

  @override
  State<_TabPane> createState() => _TabPaneState();
}

class _TabPaneState extends State<_TabPane>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: widget.active ? 1 : 0,
  );

  @override
  void didUpdateWidget(_TabPane old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _c.forward(from: 0);
    if (!widget.active) _c.value = 0;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pane = TickerMode(
      enabled: widget.active,
      child: RepaintBoundary(
        child: HiddenTabRepoGate(active: widget.active, child: widget.child),
      ),
    );
    if (!Motion.motionEnabled ||
        (MediaQuery.maybeOf(context)?.disableAnimations ?? false)) {
      return pane;
    }
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final dir = (widget.forward ? 1 : -1) * (rtl ? -1 : 1);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        if (_c.value >= 0.999) return child!;
        final t = Curves.easeOutCubic.transform(_c.value);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(10 * dir * (1 - t), 0),
            child: child,
          ),
        );
      },
      child: pane,
    );
  }
}

/// The geometry of the speed-dial fan.
///
/// Two things have to hold at the same time, and the old fixed radius could
/// not hold both:
///
///  * the buttons must not overlap — every slot is a [itemSize] circle, so
///    neighbouring slots have to stay at least [itemSize] + [gap] apart;
///  * the fan must stay inside the screen — a slot that is clamped to the
///    edge lands on top of its neighbour, and that is exactly what turned
///    the five-button fan of the dashboard into a pile of overlapping
///    circles (the old radius put them 34 pixels apart with 54 pixel
///    buttons).
///
/// So the radius is derived from the number of buttons: the more of them
/// there are, the further out they have to sit to keep the same distance.
/// The fan always opens towards the middle of the screen, and it is never
/// allowed to reach past the edges.
class _DialLayout {
  const _DialLayout({
    required this.origin,
    required this.radius,
    required this.sweep,
    required this.direction,
  });

  /// The diameter of one dial button.
  static const double itemSize = 54;

  /// The clear space kept between two neighbouring buttons.
  static const double gap = 12;

  /// How wide the fan opens, in radians (about 64 degrees). Kept below a
  /// quarter turn so the last button never drops below the button it
  /// belongs to.
  static const double maxSweep = 1.12;

  /// How close a button may come to the edge of the screen.
  static const double edge = 34;

  /// The radius the fan uses when it has room to breathe.
  static const double preferredRadius = 122;

  /// The centre of the button the fan grew out of.
  final Offset origin;

  /// The distance from [origin] to every button.
  final double radius;

  /// The angle the fan covers, in radians.
  final double sweep;

  /// Which way the fan opens: towards the middle of the screen.
  final double direction;

  factory _DialLayout.of({
    required Offset origin,
    required Size size,
    required int count,
  }) {
    // The fan opens towards the middle of the screen, so it never reaches
    // for the edge the button is anchored to.
    final direction = origin.dx > size.width / 2 ? -1.0 : 1.0;
    if (count <= 1) {
      return _DialLayout(
        origin: origin,
        radius: preferredRadius,
        sweep: 0,
        direction: direction,
      );
    }
    final spacing = itemSize + gap;
    final sweep = maxSweep;
    // The room the fan has: above the button, and towards the side it
    // opens to.
    final topRoom = origin.dy - edge;
    final sideRoom = math.max(
      1.0,
      direction > 0 ? size.width - edge - origin.dx : origin.dx - edge,
    );
    final maxRadius = math.min(topRoom, sideRoom / math.sin(sweep));
    // The radius the spacing asks for. When the screen is too small for it,
    // the buttons sit a little closer instead of being pushed on top of
    // each other.
    final wanted = math.max(
      spacing / (2 * math.sin(sweep / (2 * (count - 1)))),
      preferredRadius,
    );
    return _DialLayout(
      origin: origin,
      radius: math.min(wanted, maxRadius),
      sweep: sweep,
      direction: direction,
    );
  }

  /// The centre of the i-th button.
  Offset slot(int i, int count) {
    final spread = count <= 1 ? 0.5 : i / (count - 1);
    final a = math.pi / 2 + spread * sweep;
    return Offset(
      origin.dx + direction * -math.cos(a) * radius,
      origin.dy - math.sin(a) * radius,
    );
  }
}

class _DialItem {
  const _DialItem(this.value, this.icon, this.label, this.color);

  /// The same choice values the quick-add sheet returns.
  final String value;
  final IconData icon;

  /// Localization key.
  final String label;
  final Color color;
}

class _SpeedDialLayer extends StatefulWidget {
  const _SpeedDialLayer({
    required this.origin,
    required this.size,
    required this.items,
    required this.highlight,
    required this.onBarrier,
    required this.onPick,
  });

  final Offset origin;
  final Size size;
  final List<_DialItem> items;
  final ValueNotifier<int> highlight;
  final VoidCallback onBarrier;
  final ValueChanged<int> onPick;

  @override
  State<_SpeedDialLayer> createState() => _SpeedDialLayerState();
}

class _SpeedDialLayerState extends State<_SpeedDialLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fan = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  bool _fanStarted = false;

  /// The fan's geometry. Computed once: the layout only depends on where
  /// the button is and how many items there are, and both are fixed for as
  /// long as the dial is open.
  late final _DialLayout _layout = _DialLayout.of(
    origin: widget.origin,
    size: widget.size,
    count: widget.items.length,
  );

  @override
  void dispose() {
    _fan.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Started here rather than in `initState` so the reduced-motion preference
    // can be read: `MediaQuery` lookups are not allowed before the first
    // `didChangeDependencies`. Under reduced motion the dial is simply there,
    // already fanned out, instead of animating for 280 ms.
    if (_fanStarted) return;
    _fanStarted = true;
    if (Motion.reduced(context)) {
      _fan.value = 1;
    } else {
      _fan.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onBarrier,
      child: AnimatedBuilder(
        animation: _fan,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_fan.value);
          return Stack(
            children: [
              Positioned.fill(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.34 * t),
                ),
              ),
              Positioned.fill(
                child: ValueListenableBuilder<int>(
                  valueListenable: widget.highlight,
                  builder: (context, hi, _) => Stack(
                    children: [
                      for (var i = 0; i < widget.items.length; i++)
                        _item(context, i, t, hi == i),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _item(BuildContext context, int i, double t, bool hot) {
    final item = widget.items[i];
    final slot = _layout.slot(i, widget.items.length);
    final appear = Curves.easeOutBack.transform(
      ((t - i * 0.05) / 0.7).clamp(0.0, 1.0),
    );
    final half = _DialLayout.itemSize / 2;
    return Positioned(
      left: slot.dx - half,
      top: slot.dy - half,
      child: Opacity(
        opacity: appear.clamp(0.0, 1.0),
        child: Transform.scale(
          scale: appear,
          child: GestureDetector(
            onTap: () => widget.onPick(i),
            child: AnimatedScale(
              scale: hot ? 1.28 : 1,
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: hot
                          ? item.color
                          : item.color.withValues(alpha: 0.16),
                      border: Border.all(color: item.color, width: 1.6),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.25),
                          blurRadius: 12,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: Icon(
                      item.icon,
                      size: 24,
                      color: hot ? Colors.white : item.color,
                    ),
                  ),
                  if (hot)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.inverseSurface,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            item.label.tr,
                            style: TextStyle(
                              fontSize: FontSizes.caption,
                              fontWeight: FontWeight.w700,
                              color: Theme.of(
                                context,
                              ).colorScheme.onInverseSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Re-provides the [AppRepository] to one tab of the [IndexedStack] so a
/// hidden tab stops rebuilding on every repository change.
///
/// Every visited tab stays mounted (scroll position, expanded cards), and
/// each one watches the repository. Without this gate a transaction save
/// rebuilt all of them, including the hidden Reports and Dashboard
/// aggregates. While [active] is false, changes are only remembered; the
/// tab catches up with a single rebuild when it is shown again. The
/// provider type and tree shape never change, so no tab state is lost.
class HiddenTabRepoGate extends StatefulWidget {
  const HiddenTabRepoGate({
    super.key,
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  State<HiddenTabRepoGate> createState() => _HiddenTabRepoGateState();
}

class _HiddenTabRepoGateState extends State<HiddenTabRepoGate> {
  late final AppRepository _repo = Provider.of<AppRepository>(
    context,
    listen: false,
  );

  /// Bumped whenever the dependents of this gate must rebuild.
  int _revision = 0;
  bool _stale = false;

  @override
  void initState() {
    super.initState();
    _repo.addListener(_onRepositoryChanged);
  }

  @override
  void dispose() {
    _repo.removeListener(_onRepositoryChanged);
    super.dispose();
  }

  void _onRepositoryChanged() {
    if (!mounted) return;
    if (widget.active) {
      setState(() => _revision++);
    } else {
      _stale = true;
    }
  }

  @override
  void didUpdateWidget(HiddenTabRepoGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && _stale) {
      _stale = false;
      _revision++;
    }
  }

  @override
  Widget build(BuildContext context) {
    // The previous build's callback decides whether this update
    // notifies, so it compares the revision it was built with against
    // the current one.
    final builtRevision = _revision;
    return InheritedProvider<AppRepository>.value(
      value: _repo,
      updateShouldNotify: (_, _) => _revision != builtRevision,
      child: widget.child,
    );
  }
}
