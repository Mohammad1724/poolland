import 'package:material_ui/material_ui.dart';

import 'design.dart';

import 'package:provider/provider.dart';

import '../core/format_utils.dart';
import '../data/repository.dart';
import 'widgets/widgets.dart';

import '../core/localization.dart';

/// Initial setup: business name, opening balance, a fresh start, or sample data
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _name = TextEditingController(text: 'My VPN Business'.tr);
  final _cash = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _cash.dispose();
    super.dispose();
  }

  Future<void> _finish(AppRepository repo, {required bool demo}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // Demo data first: setupDone swaps this page out at once, so a
      // failing demo load after it went unreported (the page was gone)
      // and left a half-seeded ledger. loadDemoData keeps the settings,
      // so they are read only after it finishes.
      if (demo) await repo.loadDemoData();
      final s = repo.settings.copyWith(
        businessName: _name.text.trim().isEmpty
            ? 'My VPN Business'.tr
            : _name.text.trim(),
        openingCash: parseAmount(_cash.text),
        setupDone: true,
      );
      await repo.updateSettings(s);
    } catch (e) {
      if (mounted) {
        showSnack(
          context,
          'Setup failed: {error}'.trArgs({'error': '$e'}),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 30),
          children: [
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                onPressed: () async {
                  // The prefilled default name follows the language,
                  // unless the user already typed their own.
                  final keptDefault = _name.text == 'My VPN Business'.tr;
                  await repo.updateSettings(
                    repo.settings.copyWith(
                      languageCode: repo.settings.languageCode == 'fa'
                          ? 'en'
                          : 'fa',
                    ),
                  );
                  if (keptDefault && mounted) {
                    _name.text = 'My VPN Business'.tr;
                  }
                },
                child: Text(
                  repo.settings.languageCode == 'fa' ? 'English' : 'فارسی',
                ),
              ),
            ),
            Center(
              child: Container(
                width: 86,
                height: 86,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  Icons.shield_moon_rounded,
                  size: 44,
                  color: SemanticColors.of(context).primary,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Center(
              child: Text(
                'Poolland Ledger'.tr,
                style: TextStyle(
                  fontSize: FontSizes.headline,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: Column(
                children: [
                  Text(
                    'Personal finances and VPN business in one private app'.tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Track daily personal expenses first, while keeping your VPN business accounts separate.'
                        .tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      height: 1.8,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 26),
            CardBox(
              padding: EdgeInsets.zero,
              child: Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  leading: Icon(
                    Icons.storefront_outlined,
                    color: SemanticColors.of(context).primary,
                  ),
                  title: Text(
                    'Set up VPN business (optional)'.tr,
                    style: const TextStyle(
                      fontSize: FontSizes.body,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    'You can also do this later in Settings.'.tr,
                    style: const TextStyle(fontSize: FontSizes.caption),
                  ),
                  tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                  childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                  children: [
                    AppTextField(
                      controller: _name,
                      label: 'VPN business name (optional)'.tr,
                      icon: Icons.storefront_outlined,
                      hint: 'e.g. Alex VPN'.tr,
                    ),
                    const SizedBox(height: 14),
                    AmountField(
                      controller: _cash,
                      label: 'VPN opening cash balance (optional)'.tr,
                      currency: repo.settings.baseCurrency,
                      validator: (_) => null,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            _feature(
              context,
              Icons.account_balance_wallet_outlined,
              'Personal expenses and budgets',
              'Record everyday spending quickly and keep monthly limits visible.',
            ),
            _feature(
              context,
              Icons.people_alt_outlined,
              'Manage customers and balances',
              'Track each customer’s sales, payments, and balance in one place',
            ),
            _feature(
              context,
              Icons.vpn_key_outlined,
              'Subscriptions and expiry dates',
              'Automatic expiry reminders and one-tap renewals',
            ),
            _feature(
              context,
              Icons.insights_outlined,
              'Real profit and reports',
              'Income, expenses, monthly profit, and top customers',
            ),
            _feature(
              context,
              Icons.currency_exchange_rounded,
              'Multiple currencies',
              'Toman, US dollars, USDT, and any currency you add',
            ),
            const SizedBox(height: 24),
            Center(
              child: Column(
                children: [
                  Text(
                    'All data stays on this device'.tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                  Text(
                    'No account and no internet required'.tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      height: 1.9,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: theme.cardColor,
            border: Border(top: BorderSide(color: theme.dividerColor)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _finish(repo, demo: false),
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded),
                  label: Text('Get started'.tr),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _finish(repo, demo: true),
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  label: Text('Try with sample data first'.tr),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _feature(
    BuildContext context,
    IconData icon,
    String title,
    String sub,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              size: 17,
              color: SemanticColors.of(context).primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.tr,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  sub.tr,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    color: SemanticColors.of(context).muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
