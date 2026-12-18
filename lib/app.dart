import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'core/localization.dart';
import 'core/notifications/notify.dart';
import 'core/platform_info.dart';
import 'core/record_sales_controller.dart';
import 'core/record_sales_link.dart';
import 'data/repository.dart';
import 'ui/design.dart';
import 'ui/home_shell.dart';
import 'ui/lock/lock_screen.dart';
import 'ui/onboarding.dart';
import 'ui/permissions_intro_page.dart';
import 'ui/record_sales_coordinator.dart';
import 'ui/theme.dart';

class VpnLedgerApp extends StatefulWidget {
  const VpnLedgerApp({super.key});

  @override
  State<VpnLedgerApp> createState() => _VpnLedgerAppState();
}

class _VpnLedgerAppState extends State<VpnLedgerApp> {
  late final AppRepository _repo;
  late final RecordSalesController _recordSales;
  late Future<void> _initialization;

  final _navigatorKey = GlobalKey<NavigatorState>();
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();

  /// True until AppLockGate reports otherwise: fail closed, so the
  /// record-sales queue can never flash before the lock state is
  /// known.
  final _lockedNotifier = ValueNotifier<bool>(true);

  StreamSubscription<String>? _recordSalesLinkSubscription;
  bool _recordSalesLinksStarted = false;

  /// The current startup wait ended in an error (including the
  /// bounded-wait timeout). The underlying attempt may still finish
  /// afterwards; [_onRepositoryChanged] then recovers by itself.
  bool _startupFailed = false;

  @override
  void initState() {
    super.initState();
    _repo = AppRepository();
    _recordSales = RecordSalesController(_repo);
    _repo.addListener(_onRepositoryChanged);
    _initialization = _beginInitialization();
  }

  @override
  void dispose() {
    _repo.removeListener(_onRepositoryChanged);
    _recordSalesLinkSubscription?.cancel();
    _recordSales.dispose();
    _lockedNotifier.dispose();
    _repo.dispose();
    super.dispose();
  }

  Future<void> _beginInitialization() {
    final initialization = _repo.init();
    unawaited(
      initialization.then<void>(
        (_) => _startupFailed = false,
        onError: (Object _) {
          // The attempt may have finished in the same breath as the
          // bounded wait gave up; recover instead of stranding the
          // error screen over a ready repository.
          if (!_recoverIfReady()) _startupFailed = true;
        },
      ),
    );
    _startRecordSalesLinksWhenReady(initialization);
    return initialization;
  }

  void _retryInitialization() {
    // Repository init is single-flight: after a timeout this joins
    // the attempt already opening Hive instead of racing a second
    // open; after a real failure it starts a fresh attempt.
    setState(() => _initialization = _beginInitialization());
  }

  void _onRepositoryChanged() {
    if (_startupFailed) _recoverIfReady();
  }

  /// The database finished opening after the bounded wait gave up:
  /// leave the error screen without making the user tap retry.
  bool _recoverIfReady() {
    if (!mounted || !_repo.isReady) return false;
    _startupFailed = false;
    setState(() => _initialization = Future<void>.value());
    _startRecordSalesLinksWhenReady(_initialization);
    return true;
  }

  /// Links are ingested only once the repository (and with it the
  /// consumed-id list) is loaded. Until then the native side holds a
  /// cold link on the launch intent and the link source buffers warm
  /// ones, so nothing is lost to startup order — and a failed init
  /// leaves them buffered for the retry.
  void _startRecordSalesLinksWhenReady(Future<void> initialization) {
    initialization.then((_) {
      if (!mounted || _recordSalesLinksStarted) return;
      _recordSalesLinksStarted = true;
      _recordSalesLinkSubscription = recordSalesLinks.links.listen(
        _recordSales.ingest,
      );
      for (final uri in recordSalesLinks.takeBufferedLinks()) {
        _recordSales.ingest(uri);
      }
      recordSalesLinks.takePendingLink().then((uri) {
        if (uri != null) _recordSales.ingest(uri);
      });
    }, onError: (_) {});
  }

  /// Setup finished and the one-time permissions intro behind us:
  /// the same condition that puts HomeShell on screen. The queue
  /// additionally waits for the PIN lock (see _materialApp).
  bool get _homeReady =>
      _repo.isReady &&
      _repo.settings.setupDone &&
      (_repo.settings.permissionsIntroDone ||
          (!reminder.supported && !isAndroidPlatform));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _materialApp(home: _StartupLoading(stage: _repo.startupStage));
        }

        if (snapshot.hasError) {
          return _materialApp(
            home: _StartupError(
              error: snapshot.error,
              onRetry: _retryInitialization,
            ),
          );
        }

        return ChangeNotifierProvider<AppRepository>.value(
          value: _repo,
          child: Consumer<AppRepository>(
            builder: (context, repo, _) {
              final settings = repo.settings;
              final themeMode = switch (settings.themeMode) {
                'dark' => ThemeMode.dark,
                'light' => ThemeMode.light,
                _ => ThemeMode.system,
              };

              return _materialApp(
                locale: Locale(settings.languageCode),
                themeMode: themeMode,
                home: !settings.setupDone
                    ? const OnboardingPage()
                    // Show the one-time intro wherever the app can request
                    // at least one runtime permission (notifications or SMS).
                    : _homeReady
                    ? const HomeShell()
                    : const PermissionsIntroPage(),
                // The lock has to sit above the Navigator, not inside `home`:
                // anything the user had pushed (a customer, an edit form)
                // would otherwise stay on top of the lock screen.
                lockable: true,
              );
            },
          ),
        );
      },
    );
  }

  MaterialApp _materialApp({
    required Widget home,
    ThemeMode themeMode = ThemeMode.system,
    Locale locale = const Locale('fa'),
    bool lockable = false,
  }) {
    AppLocalization.languageCode = locale.languageCode;
    return MaterialApp(
      // The record-sales coordinator pushes its queue and shows its
      // notices through these keys, from above the Navigator.
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _messengerKey,
      title: 'Poolland — VPN Seller Ledger'.tr,
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        // Preserve the operating system's text scale. Clamping it made small
        // labels technically visible but prevented people who need larger type
        // from reading them. Layouts should adapt to accessibility settings,
        // not silently override them.
        return Directionality(
          textDirection: locale.languageCode == 'fa'
              ? TextDirection.rtl
              : TextDirection.ltr,
          child: lockable
              ? RecordSalesCoordinator(
                  controller: _recordSales,
                  navigatorKey: _navigatorKey,
                  messengerKey: _messengerKey,
                  lockedListenable: _lockedNotifier,
                  readinessListenable: _repo,
                  // The queue waits for setup, the permissions intro,
                  // and the PIN: a link opened on a locked phone
                  // shows the lock screen, and the queue only after
                  // unlock.
                  isReady: () => _homeReady && !_lockedNotifier.value,
                  child: AppLockGate(
                    lockedNotifier: _lockedNotifier,
                    child: content,
                  ),
                )
              : content,
        );
      },
      home: home,
    );
  }
}

class _StartupLoading extends StatefulWidget {
  const _StartupLoading({required this.stage});

  /// Live startup stage id from the repository.
  final ValueNotifier<String> stage;

  @override
  State<_StartupLoading> createState() => _StartupLoadingState();
}

class _StartupLoadingState extends State<_StartupLoading> {
  Timer? _ticker;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    // Ticking elapsed time proves the UI/timers are alive and lets a
    // screenshot show both the exact stage and how long it has waited.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSeconds++);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _stageLabel(String stage) {
    if (stage.startsWith('box:')) {
      return 'Opening {box}…'.trArgs({'box': stage.substring(4)});
    }
    return switch (stage) {
      'hive-init' => 'Finding the database…'.tr,
      'seeding' => 'Preparing local data…'.tr,
      'loading-data' => 'Loading your data…'.tr,
      _ => 'Preparing the app…'.tr,
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            'Preparing the app…'.tr,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<String>(
            valueListenable: widget.stage,
            builder: (context, stage, _) => Text(
              _stageLabel(stage),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface
                    .withValues(alpha: 0.5),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '{seconds} seconds elapsed'.trArgs({
              'seconds': _elapsedSeconds,
            }),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface
                  .withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    ),
  );
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error, required this.onRetry});

  final Object? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 42),
              const SizedBox(height: 12),
              Text(
                'App startup failed'.tr,
                style: TextStyle(fontSize: FontSizes.title, fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'The local database could not be opened. Please try again.'.tr,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.7),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                SelectableText(
                  '$error',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    color: Theme.of(context).colorScheme.onSurface
                        .withValues(alpha: 0.5),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text('Try again'.tr),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
