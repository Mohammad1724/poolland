import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import 'models.dart';

/// ============================================================
///  Accounting logic (pure, testable functions).
///
///  Sign convention:
///   • Positive balance = the contact owes us (receivable).
///   • Negative balance = we owe the contact (payable).
///   • credit=true on income or expense means it is charged to the contact’s account.
/// ============================================================

/// A point on the monthly chart.
class MonthPoint {
  final DateTime monthStart;
  final double income;
  final double expense;
  const MonthPoint({
    required this.monthStart,
    required this.income,
    required this.expense,
  });

  double get profit => income - expense;
}

/// Summary for a date range (all amounts are converted to the base currency).
///
/// Profit is on a **cash basis**: it moves only when money actually moves.
/// A credit sale is a receivable (shown separately in [sales] and in the
/// contact balances), not profit, until a `receive` entry collects it; a
/// credit expense is a payable (shown separately in [expense]) until it is
/// paid, either as a cash expense or through a `payablePayment`. Counting
/// one side on accrual and the other on cash — the old behaviour — made a
/// month with a large unpaid server invoice look like a loss while the
/// matching unpaid sales contributed nothing.
class Summary {
  /// Income recognized when cash is received: cash sales plus customer receipts.
  final double income;

  /// Total recorded sales/income, including unpaid credit sales.
  final double sales;

  /// Total recorded expenses, including unpaid credit expenses.
  final double expense;

  /// Cash handed back to customers (refunds with `credit == false`).
  final double refunds;

  /// Debt cancelled without cash moving (refunds with `credit == true`):
  /// the unpaid part of a cancelled credit sale. Reduces the receivable,
  /// never profit or cash, because that money was never received.
  final double creditRefunds;
  final double received; // Payments collected from customers.
  final double
  payablePayments; // Cash paid to settle previously recorded payables.
  final double incomeCash; // Direct cash sales (excludes customer collections).
  final double expenseCash; // Expenses paid in cash at recording time.
  final int txnCount;

  const Summary({
    this.income = 0,
    this.sales = 0,
    this.expense = 0,
    this.refunds = 0,
    this.creditRefunds = 0,
    this.received = 0,
    this.payablePayments = 0,
    this.incomeCash = 0,
    this.expenseCash = 0,
    this.txnCount = 0,
  });

  /// Cash actually paid out for expenses in the period: cash expenses plus
  /// settlements of previously recorded payables.
  double get expensePaid => expenseCash + payablePayments;

  double get cashIn => incomeCash + received;
  double get cashOut => expensePaid + refunds;
  double get netCash => cashIn - cashOut;

  /// Cash-basis profit. Identical to [netCash] by construction — every
  /// cash movement is either recognized income, a paid expense, or a cash
  /// refund — and kept as its own name because the UI labels it profit
  /// while the cash cards label the same number as cash flow.
  double get profit => netCash;

  static const empty = Summary();

  Map<String, double> get asMap => {
    'Income received': income,
    'Sales recorded': sales,
    'Expenses recorded': expense,
    'Expenses paid': expensePaid,
    'Cash refunds': refunds,
    'Debt cancelled': creditRefunds,
    'Received': received,
    'Payable payments': payablePayments,
    'Profit (cash)': profit,
    'Net cash': netCash,
  };
}

/// Month-end forecast extrapolated from the cash flow recorded so far
/// this Jalali month. It is a pace projection, not a promise: a salary
/// that lands on the 1st or rent paid on the 28th will bend it, which is
/// why the UI labels it as a forecast and states how many days it is
/// based on.
class MonthForecast {
  /// Days of the month already elapsed, today included (1..[totalDays]).
  final int elapsedDays;
  final int totalDays;

  /// Cash in / out from the 1st of the month through today.
  final double incomeSoFar;
  final double expenseSoFar;

  const MonthForecast({
    required this.elapsedDays,
    required this.totalDays,
    required this.incomeSoFar,
    required this.expenseSoFar,
  });

  int get remainingDays => totalDays - elapsedDays;
  double get progress => totalDays <= 0 ? 0 : elapsedDays / totalDays;
  double get _factor => elapsedDays <= 0 ? 1 : totalDays / elapsedDays;

  double get profitSoFar => incomeSoFar - expenseSoFar;
  double get projectedIncome => incomeSoFar * _factor;
  double get projectedExpense => expenseSoFar * _factor;
  double get projectedProfit => profitSoFar * _factor;
}

/// Totals across all accounts (current balance).
class Balances {
  final double receivable; // Total receivables from customers.
  final double payable; // Total amounts owed to others.
  final int debtorsCount;
  final int creditorsCount;

  const Balances({
    this.receivable = 0,
    this.payable = 0,
    this.debtorsCount = 0,
    this.creditorsCount = 0,
  });

  double get net => receivable - payable;
}

/// Customer counts for the business dashboard.
///
/// [active] and [expiring] are mutually exclusive per customer: a
/// customer with any current subscription inside the reminder window
/// counts as expiring, not active. [nearVolumeLimit] is about data
/// volume only (used/limit >= [Ledger.nearVolumeThreshold]) and never
/// inferred from expiry; subscriptions whose volume was not recorded
/// are counted in [missingVolumeSubscriptions] so the UI can say so
/// instead of presenting an undercount as fact.
class CustomerStats {
  final int total;
  final int active;
  final int expiring;
  final int nearVolumeLimit;

  /// Current, non-expired subscriptions of non-archived customers whose
  /// total and/or used volume is not recorded (or not valid).
  final int missingVolumeSubscriptions;

  /// Distinct customers behind [missingVolumeSubscriptions].
  final int missingVolumeCustomers;

  const CustomerStats({
    this.total = 0,
    this.active = 0,
    this.expiring = 0,
    this.nearVolumeLimit = 0,
    this.missingVolumeSubscriptions = 0,
    this.missingVolumeCustomers = 0,
  });
}

class Ledger {
  Ledger._();

  /// Convert a transaction amount to the base currency using its recorded exchange rate.
  static double base(Txn t) => t.amount * t.rateToBase;

  /// Whether a transaction counts as **realized income**.
  ///
  /// One definition for the whole app, because the same period is aggregated
  /// in several places — [summarize] for the summary cards and the
  /// weekly/monthly series, [byCategory] for the income breakdown, and
  /// [dailySeries] for the daily bars — and the user compares those numbers
  /// against each other on one screen.
  ///
  /// Realized income is a cash sale plus money actually collected from a
  /// contact. A credit sale is a receivable, not income: it becomes income
  /// through the `receive` entry that settles it, and counting it twice (or
  /// counting it before it is paid) is exactly what the sign convention in
  /// the README rules out.
  static bool isRecognizedIncome(Txn t) =>
      (t.kind == TxnKind.income && !t.credit) || t.kind == TxnKind.receive;

  /// Whether a transaction is a **recorded expense** (the obligation),
  /// regardless of whether it has been paid yet. Category breakdowns use
  /// this: they answer "what did we commit to spend on", and a payable
  /// settlement carries no reliable category of its own.
  static bool isRecordedExpense(Txn t) => t.kind == TxnKind.expense;

  /// Whether a transaction is cash leaving the till, for the charts.
  ///
  /// The daily/weekly/monthly bars sit next to summary cards whose profit
  /// is cash-basis, so the expense bar must be the cash outflow —
  /// cash expenses, payable settlements, and cash refunds — or the chart
  /// profit would disagree with the card above it. A credit expense and a
  /// debt-cancelling (credit) refund move no cash and are excluded.
  static bool isChartedExpense(Txn t) =>
      (t.kind == TxnKind.expense && !t.credit) ||
      t.kind == TxnKind.payablePayment ||
      (t.kind == TxnKind.refund && !t.credit);

  /// Signed cash effect of a transaction in the base currency:
  /// positive inflow, negative outflow, zero when no cash moves.
  static double cashEffect(Txn t) {
    final v = base(t);
    if (isRecognizedIncome(t)) return v;
    if (isChartedExpense(t)) return -v;
    return 0;
  }

  static bool inRange(DateTime d, DateTime? from, DateTime? to) {
    if (from != null && d.isBefore(J.startOfDay(from))) return false;
    if (to != null && d.isAfter(J.endOfDay(to))) return false;
    return true;
  }

  static Iterable<Txn> filter(
    Iterable<Txn> txns, {
    DateTime? from,
    DateTime? to,
    TxnKind? kind,
    String? customerId,
    String? categoryId,
    String? search,
    TxnScope? scope,
  }) {
    final startBound = from == null ? null : J.startOfDay(from);
    final endBound = to == null ? null : J.endOfDay(to);
    final q = (search != null && search.trim().isNotEmpty)
        ? Fmt.normalizeDigits(search.trim().toLowerCase())
        : null;
    return txns.where((t) {
      if (startBound != null && t.date.isBefore(startBound)) return false;
      if (endBound != null && t.date.isAfter(endBound)) return false;
      if (scope != null && t.scope != scope) return false;
      if (kind != null && t.kind != kind) return false;
      if (customerId != null && t.customerId != customerId) return false;
      if (categoryId != null && t.categoryId != categoryId) return false;
      if (q != null) {
        // Persian and Arabic-Indic digits are normalized on both sides so a
        // search typed with either keyboard matches stored Latin-digit data.
        if (!Fmt.normalizeDigits(t.note.toLowerCase()).contains(q) &&
            !t.amount.toStringAsFixed(0).contains(q)) {
          return false;
        }
      }
      return true;
    });
  }

  static Summary summarize(
    Iterable<Txn> txns, {
    DateTime? from,
    DateTime? to,
    String? customerId,
    TxnScope? scope,
  }) {
    double income = 0,
        sales = 0,
        expense = 0,
        refunds = 0,
        creditRefunds = 0,
        received = 0,
        payablePayments = 0,
        incomeCash = 0,
        expenseCash = 0;
    var count = 0;
    for (final t in filter(
      txns,
      from: from,
      to: to,
      customerId: customerId,
      scope: scope,
    )) {
      final v = base(t);
      count++;
      // Recognize revenue only when the money is actually there: cash sales
      // and customer collections. A credit sale stays a receivable until a
      // `receive` entry settles it. Routed through the shared predicate so
      // the charts cannot drift away from this.
      if (isRecognizedIncome(t)) income += v;
      switch (t.kind) {
        case TxnKind.income:
          sales += v;
          if (!t.credit) incomeCash += v;
          break;
        case TxnKind.expense:
          expense += v;
          if (!t.credit) expenseCash += v;
          break;
        case TxnKind.receive:
          received += v;
          break;
        case TxnKind.refund:
          // A credit refund cancels debt; only a cash refund is money out.
          if (t.credit) {
            creditRefunds += v;
          } else {
          refunds += v;
          }
          break;
        case TxnKind.payablePayment:
          payablePayments += v;
          break;
        case TxnKind.adjustment:
          // Balance correction only. It must not touch income, sales,
          // expense, refunds, receipts, or cash — counting it anywhere
          // here would distort the very reports it exists to protect.
          // (txnCount above still counts the row: it is a real entry.)
          break;
      }
    }
    return Summary(
      income: income,
      sales: sales,
      expense: expense,
      refunds: refunds,
      creditRefunds: creditRefunds,
      received: received,
      payablePayments: payablePayments,
      incomeCash: incomeCash,
      expenseCash: expenseCash,
      txnCount: count,
    );
  }

  /// Extrapolate [monthToDate] (the summary from the 1st of the current
  /// Jalali month through today) to the whole month at the same daily
  /// pace. Cash in/out are used so the projected profit stays on the
  /// same cash basis as [Summary.profit], refunds included.
  static MonthForecast forecastMonth(Summary monthToDate, {DateTime? now}) {
    final j = J.of(now ?? DateTime.now());
    return MonthForecast(
      elapsedDays: j.day,
      totalDays: j.monthLength,
      incomeSoFar: monthToDate.cashIn,
      expenseSoFar: monthToDate.cashOut,
    );
  }

  /// Base-currency value of [t] for **balances**.
  ///
  /// Without [rates] this is the snapshot value ([base]). With [rates]
  /// (code → today's rate, from `AppSettings.currentRates`) a
  /// foreign-currency row is revalued at today's rate, which is the same
  /// as keeping each contact's balance per currency and converting that
  /// at the current rate (the effect is linear in the amount). This is
  /// what keeps a 10 USD credit sale settled by a 10 USD receipt at 0
  /// after the dollar moved, instead of a phantom debt or credit equal to
  /// the rate difference. Base-currency rows are unaffected (rate 1); a
  /// currency missing from [rates] falls back to its snapshot rate.
  ///
  /// Profit and cash ([summarize]) deliberately stay on snapshot values:
  /// they are cash basis, so a receipt is worth what it was worth the day
  /// it arrived.
  static double balanceBase(Txn t, [Map<String, double>? rates]) {
    if (rates == null) return base(t);
    final rate = rates[t.currency];
    if (rate == null || !rate.isFinite || rate <= 0) return base(t);
    return t.amount * rate;
  }

  /// Effect of a transaction on a contact balance (in the base currency).
  /// See [balanceBase] for [rates].
  static double balanceEffect(Txn t, [Map<String, double>? rates]) {
    final v = balanceBase(t, rates);
    switch (t.kind) {
      case TxnKind.income:
        return t.credit ? v : 0;
      case TxnKind.expense:
        return t.credit ? -v : 0;
      case TxnKind.receive:
        return -v;
      case TxnKind.refund:
        // Two different events share this kind, told apart by `credit`:
        //
        // Cash refund (credit == false): money handed back. It reduces
        // profit and cash (see [summarize]) but settles nothing — a fully
        // paid customer who is refunded is square, and returning -v here
        // used to leave them at a negative balance, i.e. the app claimed
        // we still owed them the money we had just paid out.
        //
        // Credit refund (credit == true): the unpaid part of a cancelled
        // credit sale. No cash moves; the receivable itself is cancelled,
        // so the balance drops by the amount. Without this, cancelling an
        // unpaid sale left the customer "owing" for a service they never
        // got, and recording it as a cash refund invented a cash outflow
        // (and a loss) for money that was never received. A partly paid
        // cancellation is recorded as one of each.
        return t.credit ? -v : 0;
      case TxnKind.payablePayment:
        return v;
      case TxnKind.adjustment:
        // The whole point of the kind: move the balance, nothing else.
        // credit=true means the contact owes more, false means less.
        return t.credit ? v : -v;
    }
  }

  static List<Txn> forCustomer(Iterable<Txn> txns, String customerId) =>
      txns.where((t) => t.customerId == customerId).toList()
        ..sort((a, b) => b.date.compareTo(a.date));

  /// Contact balance in the base currency.
  static double customerBalance(
    Customer c,
    Iterable<Txn> allTxns, {
    Map<String, double>? rates,
  }) {
    var bal = c.openingBalance;
    for (final t in allTxns) {
      if (t.customerId == c.id) bal += balanceEffect(t, rates);
    }
    return bal;
  }

  /// When the current debt began: the last moment the running balance
  /// crossed from settled/creditor into debtor. Null when the customer
  /// is not a debtor, or when the debt predates the records (a positive
  /// opening balance that was never cleared) — the age is then unknown
  /// and must be omitted, never fabricated from the creation date.
  static DateTime? debtSince(
    Customer c,
    Iterable<Txn> allTxns, {
    Map<String, double>? rates,
  }) {
    final txns = forCustomer(allTxns, c.id)
      ..sort((a, b) {
        final byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.createdAt.compareTo(b.createdAt);
      });
    var bal = c.openingBalance;
    DateTime? since;
    for (final t in txns) {
      final before = bal;
      bal += balanceEffect(t, rates);
      if (before <= 0.5 && bal > 0.5) since = t.date;
      if (bal <= 0.5) since = null;
    }
    return bal > 0.5 ? since : null;
  }

  /// Most recent cash actually received from this customer, if any.
  static DateTime? lastPaymentDate(Customer c, Iterable<Txn> allTxns) {
    DateTime? latest;
    for (final t in allTxns) {
      if (t.customerId != c.id || t.kind != TxnKind.receive) continue;
      if (latest == null || t.date.isAfter(latest)) latest = t.date;
    }
    return latest;
  }

  /// Customers-list urgency rank (lower = sooner): debtor with an
  /// expired subscription, then any debtor, then near expiry, then
  /// creditor, then settled. [daysLeft] is null without a subscription.
  static int urgencyRank({
    required double balance,
    required int? daysLeft,
    required int reminderDays,
  }) {
    final debtor = balance > 0.5;
    final expired = daysLeft != null && daysLeft < 0;
    if (debtor && expired) return 0;
    if (debtor) return 1;
    if (daysLeft != null && daysLeft <= reminderDays) return 2;
    if (balance < -0.5) return 3;
    return 4;
  }

  /// Balance for each contact: customerId → amount (base currency).
  static Map<String, double> balancesByCustomer(
    List<Customer> customers,
    List<Txn> txns, {
    Map<String, double>? rates,
  }) {
    final map = <String, double>{
      for (final c in customers) c.id: c.openingBalance,
    };
    for (final t in txns) {
      final id = t.customerId;
      if (id == null || !map.containsKey(id)) continue;
      map[id] = (map[id] ?? 0) + balanceEffect(t, rates);
    }
    return map;
  }

  /// Total receivables and payables.
  ///
  /// Archived contacts are included: archiving hides a contact from the
  /// everyday lists, it does not forgive their debt (or ours). Leaving
  /// them out made a 2M receivable vanish from the dashboard and the PDF
  /// report the moment the customer was archived.
  static Balances totals(
    List<Customer> customers,
    List<Txn> txns, {
    Map<String, double>? rates,
  }) {
    final map = balancesByCustomer(customers, txns, rates: rates);
    double rec = 0, pay = 0;
    int dc = 0, cc = 0;
    for (final c in customers) {
      final b = map[c.id] ?? 0;
      if (b > 0.5) {
        rec += b;
        dc++;
      } else if (b < -0.5) {
        pay += -b;
        cc++;
      }
    }
    return Balances(
      receivable: rec,
      payable: pay,
      debtorsCount: dc,
      creditorsCount: cc,
    );
  }

  /// Net balance for each contact by currency (without conversion).
  ///
  /// Note: the opening balance is also included in the base currency so the per-currency total
  /// matches the displayed overall balance.
  ///
  /// Chips are pruned per currency at half of that currency's smallest
  /// unit ([decimals], code → decimals): a fixed 0.5 threshold hid real
  /// foreign balances such as $0.40 while still being right for Toman.
  /// A currency without an entry uses 0 decimals for the base currency
  /// and 2 otherwise.
  static Map<String, double> customerCurrencyTotals(
    Customer c,
    Iterable<Txn> txns, {
    String baseCurrency = 'IRT',
    Map<String, int>? decimals,
  }) {
    final map = <String, double>{};
    if (c.openingBalance.abs() > 0.5) {
      map[baseCurrency] = (map[baseCurrency] ?? 0) + c.openingBalance;
    }
    for (final t in txns) {
      if (t.customerId != c.id) continue;
      final delta = switch (t.kind) {
        TxnKind.income => t.credit ? t.amount : 0.0,
        TxnKind.expense => t.credit ? -t.amount : 0.0,
        TxnKind.receive => -t.amount,
        // Mirrors [balanceEffect]: only a credit refund (debt
        // cancellation) moves the balance; a cash refund does not.
        TxnKind.refund => t.credit ? -t.amount : 0.0,
        TxnKind.payablePayment => t.amount,
        // Mirrors [balanceEffect] in the entry's own currency.
        TxnKind.adjustment => t.credit ? t.amount : -t.amount,
      };
      if (delta != 0) map[t.currency] = (map[t.currency] ?? 0) + delta;
    }
    // Remove zero balances so irrelevant chips are not displayed.
    map.removeWhere(
      (code, v) => v.abs() < epsilonFor(code, baseCurrency, decimals),
    );
    return map;
  }

  /// Half of the smallest unit of [code]: below this a balance is float
  /// noise, not money.
  static double epsilonFor(
    String code,
    String baseCurrency, [
    Map<String, int>? decimals,
  ]) {
    final d = decimals?[code] ?? (code == baseCurrency ? 0 : 2);
    var e = 0.5;
    for (var i = 0; i < d; i++) {
      e /= 10;
    }
    return e;
  }

  /// Monthly series (defaults to the last six Jalali months, including the current month).
  static List<MonthPoint> monthlySeries(
    List<Txn> txns, {
    int months = 6,
    DateTime? endMonth,
    TxnScope? scope,
  }) {
    if (months <= 0) return const [];
    final end = endMonth ?? DateTime.now();
    final start = J.startOfMonth(J.addMonths(end, -(months - 1)));
    final starts = <DateTime>[
      for (var i = 0; i < months; i++) J.addMonths(start, i),
    ];
    final ends = <DateTime>[
      for (var i = 0; i < months; i++) J.endOfDay(J.endOfMonth(starts[i])),
    ];
    final income = List<double>.filled(months, 0);
    final expense = List<double>.filled(months, 0);
    final rangeStart = starts.first;
    final rangeEnd = ends.last;
    for (final t in txns) {
      final asIncome = isRecognizedIncome(t);
      final asExpense = isChartedExpense(t);
      if (!asIncome && !asExpense) continue;
      if (scope != null && t.scope != scope) continue;
      if (t.date.isBefore(rangeStart) || t.date.isAfter(rangeEnd)) continue;
      for (var i = 0; i < months; i++) {
        if (!t.date.isBefore(starts[i]) && !t.date.isAfter(ends[i])) {
          final v = base(t);
          if (asIncome) {
            income[i] += v;
          } else {
            expense[i] += v;
          }
          break;
        }
      }
    }
    return [
      for (var i = 0; i < months; i++)
        MonthPoint(
          monthStart: starts[i],
          income: income[i],
          expense: expense[i],
        ),
    ];
  }

  /// Totals by category for a date range.
  static Map<String, double> byCategory(
    List<Txn> txns,
    List<Category> categories, {
    DateTime? from,
    DateTime? to,
    TxnKind? kind,
    TxnScope? scope,
    bool? personalOnly,
  }) {
    // Subcategories roll up into their parent, so a report shows the
    // total spent on "car" including the "fuel" child, not two rows.
    final byId = {for (final c in categories) c.id: c};
    String nameOf(String? id) {
      if (id == null) return 'Uncategorized';
      var c = byId[id];
      if (c == null) return 'Uncategorized';
      final parent = c.parentId == null ? null : byId[c.parentId];
      return (parent ?? c).name;
    }

    final out = <String, double>{};
    for (final t in filter(txns, from: from, to: to, scope: scope)) {
      final recognizedIncome = isRecognizedIncome(t);
      // Categories answer "what was it for", so expenses are the recorded
      // obligations (paid or not); the cash-basis totals live in Summary.
      final isExpense = isRecordedExpense(t);
      final include = switch (kind) {
        TxnKind.income => recognizedIncome,
        TxnKind.expense => isExpense,
        null => recognizedIncome || isExpense,
        _ => false,
      };
      if (!include) continue;
      final name = nameOf(t.categoryId);
      out[name] = (out[name] ?? 0) + base(t);
    }
    return out;
  }

  /// Net cash movement by currency (original amounts, without conversion):
  /// inflows positive, outflows negative, non-cash entries excluded.
  /// Summing raw amounts regardless of direction — the old behaviour —
  /// reported a refund as if it were income in that currency.
  static Map<String, double> byCurrency(
    List<Txn> txns, {
    DateTime? from,
    DateTime? to,
    TxnKind? kind,
    TxnScope? scope,
  }) {
    final out = <String, double>{};
    for (final t in filter(
      txns,
      from: from,
      to: to,
      kind: kind,
      scope: scope,
    )) {
      final signed = isRecognizedIncome(t)
          ? t.amount
          : isChartedExpense(t)
          ? -t.amount
          : 0.0;
      if (signed != 0) out[t.currency] = (out[t.currency] ?? 0) + signed;
    }
    return out;
  }

  /// Top customers by net purchases (recorded sales minus refunds of
  /// either kind) for a date range.
  static List<MapEntry<Customer, double>> topCustomers(
    List<Customer> customers,
    List<Txn> txns, {
    DateTime? from,
    DateTime? to,
    int limit = 5,
    TxnScope? scope,
  }) {
    final byId = {for (final c in customers) c.id: c};
    final sums = <String, double>{};
    for (final t in filter(txns, from: from, to: to, scope: scope)) {
      // A refunded or cancelled sale is not a purchase the customer kept.
      final delta = switch (t.kind) {
        TxnKind.income => base(t),
        TxnKind.refund => -base(t),
        _ => 0.0,
      };
      if (delta == 0) continue;
      final id = t.customerId;
      if (id == null || !byId.containsKey(id)) continue;
      sums[id] = (sums[id] ?? 0) + delta;
    }
    sums.removeWhere((_, v) => v <= 0);
    final list =
        sums.entries.map((e) => MapEntry(byId[e.key]!, e.value)).toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    return list.take(limit).toList();
  }

  /// Subscription status.
  static SubStatus subStatus(
    Subscription s, {
    DateTime? now,
    int reminderDays = 3,
  }) {
    final n = J.startOfDay(now ?? DateTime.now());
    final end = J.startOfDay(s.endDate);
    if (end.isBefore(n)) return SubStatus.expired;
    final left = J.daysBetween(n, end);
    return left <= reminderDays ? SubStatus.expiringSoon : SubStatus.active;
  }

  /// Days remaining (negative means expired).
  static int daysLeft(Subscription s, {DateTime? now}) {
    final n = J.startOfDay(now ?? DateTime.now());
    return J.daysBetween(n, J.startOfDay(s.endDate));
  }

  /// Whether [s] has been superseded by a newer subscription for the same
  /// customer and service plan.
  static bool isSuperseded(Subscription s, List<Subscription> all) {
    final end = J.startOfDay(s.endDate);
    for (final other in all) {
      if (other.id == s.id) continue;
      if (other.customerId != s.customerId) continue;
      if (other.planName != s.planName) continue;
      if (J.startOfDay(other.endDate).isAfter(end)) return true;
    }
    return false;
  }

  static Map<(String, String), (DateTime, String, DateTime?)>
  _groupMaxEndsByPlan(List<Subscription> all) {
    final map = <(String, String), (DateTime, String, DateTime?)>{};
    for (final s in all) {
      final key = (s.customerId, s.planName);
      final end = J.startOfDay(s.endDate);
      final cur = map[key];
      if (cur == null) {
        map[key] = (end, s.id, null);
      } else {
        final (max1, id1, max2) = cur;
        if (s.id == id1) {
          if (end.isAfter(max1)) map[key] = (end, id1, max2);
        } else if (end.isAfter(max1)) {
          map[key] = (end, s.id, max1);
        } else if (max2 == null || end.isAfter(max2)) {
          map[key] = (max1, id1, end);
        }
      }
    }
    return map;
  }

  static bool _isSupersededWithGroupMax(
    Subscription s,
    Map<(String, String), (DateTime, String, DateTime?)> groupMax,
  ) {
    final cur = groupMax[(s.customerId, s.planName)];
    if (cur == null) return false;
    final (max1, id1, max2) = cur;
    final otherMax = s.id == id1 ? max2 : max1;
    return otherMax != null && otherMax.isAfter(J.startOfDay(s.endDate));
  }

  /// Single-pass $O(S)$ computation of all subscription IDs superseded by a
  /// later-ending subscription (with a distinct ID) for the same
  /// `(customerId, planName)` pair.
  static Set<String> supersededIds(List<Subscription> all) {
    if (all.length <= 1) return const <String>{};
    final groupMax = _groupMaxEndsByPlan(all);
    final out = <String>{};
    for (final s in all) {
      if (_isSupersededWithGroupMax(s, groupMax)) {
        out.add(s.id);
      }
    }
    return out;
  }

  /// Subscriptions nearing expiry or already expired (for alerts).
  static List<Subscription> alerts(
    List<Subscription> subs, {
    DateTime? now,
    int reminderDays = 3,
    int expiredWithinDays = 14,
  }) {
    final n = J.startOfDay(now ?? DateTime.now());
    final groupMax = _groupMaxEndsByPlan(subs);
    final out = subs.where((s) {
      if (_isSupersededWithGroupMax(s, groupMax)) return false;
      final left = J.daysBetween(n, J.startOfDay(s.endDate));
      if (left >= 0) return left <= reminderDays;
      return -left <= expiredWithinDays;
    }).toList()..sort((a, b) => a.endDate.compareTo(b.endDate));
    return out;
  }

  static int activeCount(List<Subscription> subs, {DateTime? now}) =>
      subs.where((s) => subStatus(s, now: now) != SubStatus.expired).length;

  /// Used/limit ratio at or above which a subscription counts as
  /// «در حال محدود شدن» (volume near exhaustion).
  static const double nearVolumeThreshold = 0.80;

  /// Dashboard customer counts. Only current (non-superseded)
  /// subscriptions of non-archived customers are considered; expired
  /// subscriptions count for nothing here — in particular they are
  /// never reported as near the volume limit.
  static CustomerStats customerStats(
    List<Customer> customers,
    List<Subscription> subscriptions, {
    DateTime? now,
    int reminderDays = 3,
  }) {
    final live = customers.where((c) => !c.archived).toList();
    final liveIds = live.map((c) => c.id).toSet();
    final superseded = supersededIds(subscriptions);
    final activeIds = <String>{};
    final expiringIds = <String>{};
    final nearVolumeIds = <String>{};
    final missingVolumeCustomerIds = <String>{};
    var missingVolumeSubscriptions = 0;

    for (final sub in subscriptions) {
      if (!liveIds.contains(sub.customerId)) continue;
      if (superseded.contains(sub.id)) continue;
      final status = subStatus(sub, now: now, reminderDays: reminderDays);
      if (status == SubStatus.expired) continue;
      if (status == SubStatus.expiringSoon) {
        expiringIds.add(sub.customerId);
      } else {
        activeIds.add(sub.customerId);
      }
      final ratio = sub.volumeRatio;
      if (ratio == null) {
        missingVolumeSubscriptions++;
        missingVolumeCustomerIds.add(sub.customerId);
      } else if (ratio >= nearVolumeThreshold) {
        nearVolumeIds.add(sub.customerId);
      }
    }
    // Expiring wins over active for the same customer.
    activeIds.removeAll(expiringIds);

    return CustomerStats(
      total: live.length,
      active: activeIds.length,
      expiring: expiringIds.length,
      nearVolumeLimit: nearVolumeIds.length,
      missingVolumeSubscriptions: missingVolumeSubscriptions,
      missingVolumeCustomers: missingVolumeCustomerIds.length,
    );
  }

  /// Suggested renewal end date (using Jalali months).
  static DateTime suggestEnd(DateTime start, int months) =>
      J.addMonths(start, months);

  /// Total expenses for a category and date range (in the base currency).
  ///
  /// When [categories] is supplied, expenses recorded under direct
  /// subcategories of [categoryId] also count toward the parent category.
  static double spentIn(
    List<Txn> txns,
    String categoryId, {
    DateTime? from,
    DateTime? to,
    TxnScope? scope,
    List<Category>? categories,
  }) {
    final childIds = categories == null
        ? const <String>{}
        : categories
              .where((c) => c.parentId == categoryId)
              .map((c) => c.id)
              .toSet();
    var total = 0.0;
    for (final t in filter(
      txns,
      from: from,
      to: to,
      kind: TxnKind.expense,
      scope: scope,
    )) {
      final cid = t.categoryId;
      if (cid != categoryId && !childIds.contains(cid)) continue;
      total += base(t);
    }
    return total;
  }

  /// Daily series from [days] ago through today.
  ///
  /// Single pass over the transactions: each one is placed in its day bucket
  /// directly. The previous implementation re-scanned the whole list twice per
  /// day (sixty passes for a 30-day chart), which made the personal page
  /// noticeably janky once a ledger grew to a few thousand rows.
  ///
  /// Buckets follow the same recognition as [weeklySeries] and
  /// [monthlySeries] — [isRecognizedIncome] and [isChartedExpense] — because
  /// all three sit behind one Daily/Weekly/Monthly switch on the same card.
  /// They used to disagree: the daily bars summed *every* `income` entry
  /// regardless of `credit` and ignored customer receipts entirely, so for a
  /// seller whose sales are mostly on credit the daily chart showed money the
  /// summary card right above it did not count, and the three modes of one
  /// chart told three different stories about one month.
  static List<DayPoint> dailySeries(
    List<Txn> txns, {
    int days = 30,
    DateTime? endDay,
    TxnScope? scope,
  }) {
    if (days <= 0) return const [];
    final end = J.startOfDay(endDay ?? DateTime.now());
    final start = J.addDays(end, -(days - 1));
    final income = List<double>.filled(days, 0);
    final expense = List<double>.filled(days, 0);
    for (final t in txns) {
      final asIncome = isRecognizedIncome(t);
      final asExpense = isChartedExpense(t);
      if (!asIncome && !asExpense) continue;
      if (scope != null && t.scope != scope) continue;
      final day = J.startOfDay(t.date);
      if (day.isBefore(start) || day.isAfter(end)) continue;
      final index = J.daysBetween(start, day);
      if (index < 0 || index >= days) continue;
      final v = base(t);
      if (asIncome) {
        income[index] += v;
      } else {
        expense[index] += v;
      }
    }
    return [
      for (var i = 0; i < days; i++)
        DayPoint(
          day: J.addDays(start, i),
          income: income[i],
          expense: expense[i],
        ),
    ];
  }

  /// Weekly series from [weeks] ago through the current week.
  static List<DayPoint> weeklySeries(
    List<Txn> txns, {
    int weeks = 12,
    DateTime? endDay,
    TxnScope? scope,
  }) {
    if (weeks <= 0) return const [];
    final end = J.startOfDay(endDay ?? DateTime.now());
    final start = J.addDays(end, -(weeks * 7 - 1));
    final income = List<double>.filled(weeks, 0);
    final expense = List<double>.filled(weeks, 0);
    for (final t in txns) {
      final asIncome = isRecognizedIncome(t);
      final asExpense = isChartedExpense(t);
      if (!asIncome && !asExpense) continue;
      if (scope != null && t.scope != scope) continue;
      final day = J.startOfDay(t.date);
      if (day.isBefore(start) || day.isAfter(end)) continue;
      final index = J.daysBetween(start, day) ~/ 7;
      if (index < 0 || index >= weeks) continue;
      final v = base(t);
      if (asIncome) {
        income[index] += v;
      } else {
        expense[index] += v;
      }
    }
    return [
      for (var i = 0; i < weeks; i++)
        DayPoint(
          day: J.addDays(start, i * 7),
          income: income[i],
          expense: expense[i],
          label: 'Week',
        ),
    ];
  }
}

/// A point on a daily or weekly chart.
class DayPoint {
  final DateTime day;
  final double income;
  final double expense;
  final String label;

  const DayPoint({
    required this.day,
    required this.income,
    required this.expense,
    this.label = 'Day',
  });
}
