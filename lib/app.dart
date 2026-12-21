import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:provider/provider.dart';

import 'core/app_task_return.dart';
import 'core/localization.dart';
import 'core/notifications/notify.dart';
import 'core/platform_info.dart';
import 'core/record_sales_controller.dart';
import 'core/record_sales_link.dart';
import 'core/sms/sms_access.dart';
import 'core/sms/sms_models.dart';
import 'data/repository.dart';
import 'ui/design.dart';
import 'ui/forms/sms_review_sheet.dart';
import 'ui/home_shell.dart';
import 'ui/motion_kit.dart';
import 'ui/lock/lock_screen.dart';
import 'ui/widgets/widgets.dart';
import 'ui/onboarding.dart';
import 'ui/permissions_intro_page.dart';
import 'ui/record_sales_coordinator.dart';
import 'ui/theme.dart';

class VpnLedgerApp extends StatefulWidget {
  const VpnLedgerApp({super.key, this.repository});

  /// Injectable for startup tests; production creates its own.
  final AppRepository? repository;

  @override
  State<VpnLedgerApp> createState() => _VpnLedgerAppState();
}

class _VpnLedgerAppState extends State<VpnLedgerApp>
    with WidgetsBindingObserver {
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

  // --- Bank-SMS notification quick review ---
  // A notification tap is a one-job visit: the review sheet opens
  // directly over a plain dim background, never over the dashboard,
  // and recording hands the screen back. [_quickLaunch] suppresses
  // HomeShell entirely for a cold start from a notification, so the
  // full app never flashes open only to close again after saving.
  final List<SmsMessage> _quickSmsQueue = [];
  final Set<String> _handledQuickSmsKeys = {};
  StreamSubscription<SmsMessage>? _smsTapSubscription;
  bool _quickSmsOpen = false;
  bool _quickLaunch = false;
  bool _quickLaunchCheckDone = !isAndroidPlatform;

  /// Set by the loading screen's own ticker when startup has waited
  /// too long. On the user's phone the Future.timeout in the
  /// repository never surfaced while the loading ticker ran for
  /// 159 s, so the watchdog lives in the widget whose timer is
  /// proven to fire, not in the future being waited on.
  Object? _watchdogError;

  /// Ready-recovery already applied, so later repository
  /// notifications do not keep replacing the initialization future.
  bool _recoveredWhenReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repo = widget.repository ?? AppRepository();
    _recordSales = RecordSalesController(_repo);
    _repo.addListener(_onRepositoryChanged);
    _syncLanguageCode();
    _lockedNotifier.addListener(_maybeOpenQuickSms);
    _smsTapSubscription = smsAccess.notificationTaps.listen(_enqueueQuickSms);
    for (final message in smsAccess.takeBufferedNotificationTaps()) {
      _enqueueQuickSms(message);
    }
    unawaited(_checkColdQuickLaunch());
    _initialization = _beginInitialization();
  }

  @override
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The user left and came back by hand while a return to the
    // previous app was counting down (record-sales queue finished,
    // SMS notification recorded): they are using poolland
    // manually now, so it must not step back under them.
    if (state == AppLifecycleState.resumed) appTaskReturn.cancel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repo.removeListener(_onRepositoryChanged);
    _recordSalesLinkSubscription?.cancel();
    _smsTapSubscription?.cancel();
    _lockedNotifier.removeListener(_maybeOpenQuickSms);
    _recordSales.dispose();
    _lockedNotifier.dispose();
    if (widget.repository == null) _repo.dispose();
    super.dispose();
  }

  Future<void> _beginInitialization({bool forceNewAttempt = false}) {
    final initialization = _repo.init(forceNewAttempt: forceNewAttempt);
    unawaited(
      initialization.then<void>(
        (_) => _syncLanguageCode(),
        onError: (Object _) {
          // The attempt may have finished in the same breath as the
          // bounded wait gave up; recover instead of stranding the
          // error screen over a ready repository.
          _recoverIfReady();
        },
      ),
    );
    _startRecordSalesLinksWhenReady(initialization);
    return initialization;
  }

  Future<void> _checkColdQuickLaunch() async {
    final message = await smsAccess.takePendingNotification();
    if (!mounted) return;
    setState(() {
      _quickLaunchCheckDone = true;
      if (message != null) {
        _quickLaunch = true;
        _enqueueQuickSms(message);
      }
    });
    _maybeOpenQuickSms();
  }

  void _enqueueQuickSms(SmsMessage message) {
    if (_handledQuickSmsKeys.contains(message.key) ||
        _quickSmsQueue.any((item) => item.key == message.key)) {
      return;
    }
    _quickSmsQueue.add(message);
    _maybeOpenQuickSms();
  }

  /// Opens the next queued notification review as a sheet over a
  /// dim background — no SmsPage list, no dashboard underneath on a
  /// cold launch. Waits for the repository and the PIN lock, like
  /// the record-sales queue.
  void _maybeOpenQuickSms() {
    if (!mounted || _quickSmsOpen || _quickSmsQueue.isEmpty) return;
    if (!_repo.isReady) return;
    if (!_homeReady) {
      // Setup/permissions still pending: do not strand the user on
      // the blank quick-launch background; the sheet opens over the
      // home shell once setup finishes.
      if (_quickLaunch) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _quickLaunch) {
            setState(() => _quickLaunch = false);
          }
        });
      }
      return;
    }
    if (_lockedNotifier.value) return;
    final navigator = _navigatorKey.currentState;
    if (navigator == null) return;
    final message = _quickSmsQueue.removeAt(0);
    _handledQuickSmsKeys.add(message.key);
    // Claim the sheet before importing: importInboxSms notifies
    // synchronously, which re-enters this method through
    // _onRepositoryChanged. Setting the flag only afterwards let a
    // second queued tap open its own sheet first, stacking two.
    _quickSmsOpen = true;
    ParsedSms? suggestion;
    try {
      suggestion = _repo.smsSuggestions
          .where((sms) => sms.key == message.key)
          .firstOrNull;
      if (suggestion == null) {
        _repo.importInboxSms([message]);
        suggestion = _repo.smsSuggestions
            .where((sms) => sms.key == message.key)
            .firstOrNull;
      }
    } catch (_) {
      // A failed import must not wedge the guard: with the flag left
      // set, no notification sheet would open again for the rest of
      // the session. The message is already marked handled, so move
      // on to the next queued tap (or hand the screen back).
      _quickSmsOpen = false;
      _finishQuickSms(null);
      return;
    }
    unawaited(_presentQuickSms(suggestion));
  }

  Future<void> _presentQuickSms(ParsedSms? suggestion) async {
    bool? recorded;
    try {
      final navigator = _navigatorKey.currentState;
      final messenger = _messengerKey.currentState;
      final overlayContext = navigator?.overlay?.context;
      if (suggestion == null || overlayContext == null) {
        if (messenger != null) {
          showMessengerSnack(
            messenger,
            'No matching bank transaction was found for this SMS.',
            duration: const Duration(milliseconds: 1800),
          );
        }
      } else {
        final sms = suggestion;
        recorded = await showLedgerSheet<bool>(
          overlayContext,
          builder: (_) => SmsReviewSheet(
            sms: sms,
            initialCustomer: _repo.matchCustomerForSms(sms),
          ),
        );
        if (recorded == true && messenger != null) {
          showMessengerSnack(
            messenger,
            'Transaction recorded from SMS',
            duration: const Duration(milliseconds: 1800),
          );
        }
      }
    } catch (_) {
      // Same guard as the import above: a sheet or snackbar failure
      // must not leave _quickSmsOpen set and silently swallow every
      // later notification tap. Fall through to the finish step so
      // the next queued tap still opens.
    } finally {
      _quickSmsOpen = false;
    }
    _finishQuickSms(recorded);
  }

  /// After one quick review ends — recorded, dismissed, or failed:
  /// open the next queued tap, or hand the screen back.
  void _finishQuickSms(bool? recorded) {
    if (!mounted) return;
    if (_quickSmsQueue.isNotEmpty) {
      _maybeOpenQuickSms();
      return;
    }
    // One job done (recorded or dismissed): hand the screen back
    // instead of revealing the full app. A touch cancels the return
    // and reveals HomeShell for manual use (see the Listener below).
    appTaskReturn.schedule(
      Duration(milliseconds: recorded == true ? 1900 : 350),
      onFired: () {
        if (mounted && _quickLaunch) {
          setState(() => _quickLaunch = false);
        }
      },
    );
  }

  void _retryInitialization() {
    // Force a fresh attempt: joining a wedged attempt forever is
    // what stranded the loading screen. Hive joins a same-name
    // openBox to the attempt already in flight, so this cannot
    // race a second open against the first or touch stored data.
    setState(() {
      _watchdogError = null;
      _initialization = _beginInitialization(forceNewAttempt: true);
    });
  }

  void _onStartupWatchdog(String stage, int elapsedSeconds) {
    if (!mounted || _watchdogError != null) return;
    // Ready is terminal good news, never a watchdog error: leave
    // the loading screen even if the waited-on future never
    // completes (the 1.7.36 screenshot: stage 'ready', 254 s).
    if (_repo.isReady) {
      _recoverIfReady();
      return;
    }
    setState(() {
      _watchdogError = TimeoutException(
        'Opening the local database took too long '
        '(stage: $stage, attempt: ${_repo.startupAttempts}, '
        'waited: ${elapsedSeconds}s). '
        'Your data has not been changed.',
      );
    });
  }

  /// Keeps the global translation language in step with the
  /// settings. Done here (and once in initState) rather than inside
  /// build, so building never mutates global state. This listener is
  /// registered before the provider's, so the language is already
  /// switched when the app subtree rebuilds for the new locale.
  void _syncLanguageCode() {
    final code = _repo.isReady ? _repo.settings.languageCode : 'fa';
    if (AppLocalization.languageCode != code) {
      AppLocalization.languageCode = code;
    }
  }

  void _onRepositoryChanged() {
    _syncLanguageCode();
    _maybeOpenQuickSms();
    // Whenever the repository becomes ready — not only after a
    // failure or watchdog error — the loading screen must go.
    // Before 1.7.37 this listener ignored the ready notification
    // on the happy path, so if the init future then never
    // completed, nothing ever rebuilt the parent and the spinner
    // stayed over a fully loaded ledger.
    if (_repo.isReady) _recoverIfReady();
  }

  /// The database finished opening after the bounded wait gave up:
  /// leave the error screen without making the user tap retry.
  bool _recoverIfReady() {
    if (!mounted || !_repo.isReady) return false;
    _watchdogError = null;
    if (!_recoveredWhenReady) {
      _recoveredWhenReady = true;
      setState(() {
        _initialization = Future<void>.value();
      });
      _startRecordSalesLinksWhenReady(_initialization);
    }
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
        if (!mounted) return;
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
        // Ready wins over every stale snapshot: a waiting or
        // errored init future must never keep the loading/error
        // screen over a loaded ledger.
        if (_repo.isReady) return _readyApp();

        if (_watchdogError != null) {
          return _materialApp(
            home: _StartupError(
              error: _watchdogError,
              onRetry: _retryInitialization,
            ),
          );
        }

        if (snapshot.connectionState != ConnectionState.done) {
          return _materialApp(
            home: _StartupLoading(
              stageId: () => _repo.startupStageId,
              attempts: () => _repo.startupAttempts,
              onWatchdog: _onStartupWatchdog,
            ),
          );
        }

        if (snapshot.hasError) {
          return _materialApp(
            home: _StartupError(
              error: snapshot.error,
              onRetry: _retryInitialization,
            ),
          );
        }

        return _readyApp();
      },
    );
  }

  Widget _readyApp() {
    return ChangeNotifierProvider<AppRepository>.value(
      value: _repo,
      // Only the few settings the root depends on: a transaction
      // save must not rebuild MaterialApp, the coordinator and the
      // lock gate.
      child: Selector<AppRepository, (String, String, bool, bool)>(
        selector: (_, repo) => (
          repo.settings.themeMode,
          repo.settings.languageCode,
          repo.settings.setupDone,
          _homeReady,
        ),
        builder: (context, root, _) {
          final (themeModeName, languageCode, setupDone, homeReady) = root;
          final themeMode = switch (themeModeName) {
            'dark' => ThemeMode.dark,
            'light' => ThemeMode.light,
            _ => ThemeMode.system,
          };

          return _materialApp(
            locale: Locale(languageCode),
            themeMode: themeMode,
            home: !setupDone
                ? const OnboardingPage()
                // Cold start from a bank-SMS notification: a plain
                // background behind the review sheet, so the full
                // app never flashes open for a one-transaction visit.
                // The check flag also covers the brief window before
                // the launch intent is read.
                : homeReady && (_quickLaunch || !_quickLaunchCheckDone)
                ? const Scaffold(backgroundColor: Color(0xFF14181D))
                // Show the one-time intro wherever the app can request
                // at least one runtime permission (notifications or SMS).
                : homeReady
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
  }

  MaterialApp _materialApp({
    required Widget home,
    ThemeMode themeMode = ThemeMode.system,
    Locale locale = const Locale('fa'),
    bool lockable = false,
  }) {
    // Only the ready app owns the global navigator/messenger keys.
    // Sharing them with the loading/error MaterialApp moved the
    // Navigator state (and its initial loading route) into the
    // ready app, so a fully loaded ledger stayed under the
    // preparing screen; the record-sales queue pushed over it and
    // popped back to it. Loading/error get fresh navigators.
    return MaterialApp(
      // The record-sales coordinator pushes its queue and shows its
      // notices through these keys, from above the Navigator.
      navigatorKey: lockable ? _navigatorKey : null,
      scaffoldMessengerKey: lockable ? _messengerKey : null,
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
          // Any touch cancels a scheduled return to the previous
          // app: the countdown only runs while the user is doing
          // nothing but reading the confirmation (or deciding on
          // its Undo, whose tap cancels the return before the
          // event re-queues). Touching anything else is manual
          // use, and the app stays.
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) {
              appTaskReturn.cancel();
              // Touching after the quick review means manual use:
              // reveal the full app instead of the blank background.
              if (_quickLaunch && !_quickSmsOpen && mounted) {
                setState(() => _quickLaunch = false);
              }
            },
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
          ),
        );
      },
      home: home,
    );
  }
}

class _StartupLoading extends StatefulWidget {
  const _StartupLoading({
    required this.stageId,
    required this.attempts,
    required this.onWatchdog,
  });

  /// Live startup stage id, read fresh on every ticker rebuild
  /// rather than through a notifier: the 1.7.35 screenshot showed
  /// the stage line frozen at the default label while this ticker
  /// ran for 159 s, so the diagnostic must not depend on a single
  /// notification mechanism.
  final String Function() stageId;
  final int Function() attempts;

  /// Called once when startup has waited past the watchdog limit.
  /// The watchdog lives in this widget's ticker — the one timer
  /// proven to fire on the user's phone — instead of relying on
  /// the waited-on future's own timeout.
  final void Function(String stage, int elapsedSeconds) onWatchdog;

  static const int watchdogSeconds = 25;

  @override
  State<_StartupLoading> createState() => _StartupLoadingState();
}

class _StartupLoadingState extends State<_StartupLoading> {
  Timer? _ticker;
  int _elapsedSeconds = 0;
  bool _watchdogFired = false;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _elapsedSeconds++);
      if (!_watchdogFired &&
          _elapsedSeconds >= _StartupLoading.watchdogSeconds) {
        _watchdogFired = true;
        widget.onWatchdog(widget.stageId(), _elapsedSeconds);
      }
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
      'path-lookup' || 'hive-init' => 'Finding the database…'.tr,
      'seeding' => 'Preparing local data…'.tr,
      'loading-data' => 'Loading your data…'.tr,
      'ready' => 'Data loaded…'.tr,
      _ => 'Preparing the app…'.tr,
    };
  }

  @override
  Widget build(BuildContext context) {
    final stage = widget.stageId();
    final muted = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.5);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              'Preparing the app…'.tr,
              style: TextStyle(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
            const SizedBox(height: 8),
            Text(_stageLabel(stage), style: TextStyle(color: muted)),
            const SizedBox(height: 4),
            // Raw stage id + attempt, untranslated on purpose: a
            // screenshot must name the exact wait point even if a
            // label mapping is missing.
            Text(
              '$stage · attempt ${widget.attempts()}',
              style: TextStyle(color: muted),
              textDirection: TextDirection.ltr,
            ),
            const SizedBox(height: 4),
            Text(
              '{seconds} seconds elapsed'.trArgs({
                'seconds': _elapsedSeconds,
              }),
              style: TextStyle(color: muted),
            ),
          ],
        ),
      ),
    );
  }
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
