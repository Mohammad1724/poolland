import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../design.dart';

import 'package:provider/provider.dart';

import '../../core/app_lock.dart';
import '../../core/biometrics.dart';
import '../../core/localization.dart';
import '../../core/window_security.dart';
import '../../data/repository.dart';
import 'pin_pad.dart';

/// Covers the app with [LockScreen] while the PIN lock is engaged.
///
/// Mount this above the Navigator (via `MaterialApp.builder`), not inside
/// `home`, or any pushed route will be drawn on top of the lock.
///
/// The app underneath stays mounted and merely stops being painted, so
/// unlocking puts the user back on exactly the screen — and the half-filled
/// form — they left.
///
/// The gate only re-locks on resume after the app has been in the background
/// for [_backgroundGrace]. Without that grace period the lock would fire
/// every time a system picker takes over the screen — choosing a backup file
/// or a notification tone both background the activity — and the user would
/// be asked for their PIN in the middle of a task they just started.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child, this.lockedNotifier});

  final Widget child;

  /// Mirrors whether the lock currently covers the app, for features
  /// that must wait for unlock before showing anything (the
  /// record-sales queue). Updated after the frame that changes it.
  final ValueNotifier<bool>? lockedNotifier;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  static const Duration _backgroundGrace = Duration(seconds: 60);

  bool _unlocked = true;
  DateTime? _backgroundedAt;
  late final AppRepository _repo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repo = context.read<AppRepository>();
    // Only start locked if a PIN already exists. Turning the lock on later,
    // from Settings, must not throw the user out of the session they are in.
    _unlocked = !_repo.hasAppLock;
    // FLAG_SECURE follows the PIN lock: secure while it is on, ordinary
    // (screenshot-able) while it is off. The repository notifies on every
    // settings change, so toggling the PIN or restoring a backup re-syncs.
    _syncWindowSecurity();
    _repo.addListener(_syncWindowSecurity);
  }

  @override
  void dispose() {
    _repo.removeListener(_syncWindowSecurity);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _syncWindowSecurity() {
    unawaited(WindowSecurity.sync(hasAppLock: _repo.hasAppLock));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.paused) {
      _backgroundedAt = DateTime.now();
      return;
    }
    // Ignore `inactive`: it fires for a pulled-down notification shade and
    // for the app switcher, neither of which means the phone changed hands.
    if (state != AppLifecycleState.resumed) return;

    final leftAt = _backgroundedAt;
    _backgroundedAt = null;
    final away = leftAt == null ? null : DateTime.now().difference(leftAt);
    // A negative gap means the clock was moved back while away: lock.
    final awayLongEnough =
        away != null && (away.isNegative || away >= _backgroundGrace);
    if (awayLongEnough && _unlocked) {
      setState(() => _unlocked = false);
      // Synchronous, not post-frame: a record-sales link that brings
      // the app forward arrives in the same breath as this resume,
      // and its queue/notices must see the lock already closed.
      widget.lockedNotifier?.value = _repo.hasAppLock;
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = context.watch<AppRepository>().hasAppLock && !_unlocked;
    final notifier = widget.lockedNotifier;
    if (notifier != null && notifier.value != locked) {
      // After this frame: notifying during build would rebuild
      // listeners (the record-sales coordinator) mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && notifier.value != locked) notifier.value = locked;
      });
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        // Always child 0, locked or not, so the Navigator below keeps its
        // element and never rebuilds its route stack from scratch.
        Visibility(
          visible: !locked,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: widget.child,
        ),
        if (locked)
          LockScreen(
            onUnlocked: () {
              setState(() => _unlocked = true);
              widget.lockedNotifier?.value = false;
            },
          ),
      ],
    );
  }
}

/// Full-screen PIN prompt shown by [AppLockGate].
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.onUnlocked});

  final VoidCallback onUnlocked;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _entry = '';
  bool _wrong = false;
  bool _biometricsAvailable = false;
  bool _promptOpen = false;
  bool _checking = false;
  Timer? _lockoutTicker;

  @override
  void initState() {
    super.initState();
    _offerBiometrics();
    _syncLockoutTicker();
  }

  @override
  void dispose() {
    _lockoutTicker?.cancel();
    super.dispose();
  }

  /// While the PIN throttle is engaged, tick once a second so the
  /// countdown is honest and the keypad re-enables by itself.
  void _syncLockoutTicker() {
    _lockoutTicker?.cancel();
    _lockoutTicker = null;
    final repo = context.read<AppRepository>();
    // Re-read the device's monotonic clock: the countdown must follow real
    // elapsed time (including while the phone slept), never the wall clock.
    unawaited(repo.refreshPinClock());
    if (repo.pinLockedUntil == null) return;
    _lockoutTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      unawaited(repo.refreshPinClock());
      setState(() {});
      if (context.read<AppRepository>().pinLockedUntil == null) {
        _lockoutTicker?.cancel();
        _lockoutTicker = null;
      }
    });
  }

  /// Show the fingerprint sheet straight away when it is switched on, so the
  /// common case is one touch and no typing.
  Future<void> _offerBiometrics() async {
    if (!context.read<AppRepository>().biometricUnlock) return;
    if (!await Biometrics.isAvailable()) return;
    if (!mounted) return;
    setState(() => _biometricsAvailable = true);
    await _runBiometricPrompt();
  }

  Future<void> _runBiometricPrompt() async {
    if (_promptOpen) return;
    setState(() => _promptOpen = true);
    final outcome = await Biometrics.prompt();
    if (!mounted) return;
    setState(() => _promptOpen = false);

    if (outcome == BiometricOutcome.success) {
      await context.read<AppRepository>().clearPinAttempts();
      if (!mounted) return;
      widget.onUnlocked();
    } else if (outcome == BiometricOutcome.failed) {
      // Hide the shortcut instead of nagging: the PIN still works, and a
      // sensor that just refused is unlikely to do better on a retry.
      setState(() => _biometricsAvailable = false);
    }
    // BiometricOutcome.canceled: they would rather type the PIN, so the
    // keypad is left exactly as it was.
  }

  void _append(String digit) {
    if (_checking || _entry.length >= AppLock.maxPinLength) return;
    setState(() {
      _entry += digit;
      _wrong = false;
    });
  }

  void _backspace() {
    if (_entry.isEmpty) return;
    setState(() {
      _entry = _entry.substring(0, _entry.length - 1);
      _wrong = false;
    });
  }

  Future<void> _submit() async {
    if (_checking) return;
    setState(() => _checking = true);
    // Throttled attempt: wrong PINs are counted on disk and entry
    // locks for a growing interval, so the keypad cannot be used to
    // guess a 4-digit PIN by brute force.
    final result = await context.read<AppRepository>().attemptPin(_entry);
    if (!mounted) return;
    setState(() => _checking = false);
    if (result == PinAttemptResult.success) {
      widget.onUnlocked();
      return;
    }
    setState(() {
      _entry = '';
      _wrong = result == PinAttemptResult.wrong;
    });
    _syncLockoutTicker();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final repo = context.watch<AppRepository>();
    final lockRemaining = repo.pinLockRemaining;
    final lockedOut = lockRemaining > Duration.zero;
    final canSubmit =
        !_checking && !lockedOut && _entry.length >= AppLock.minPinLength;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 44,
                  color: SemanticColors.of(context).primary,
                ),
                const SizedBox(height: 14),
                Text(
                  'Poolland is locked'.tr,
                  style: const TextStyle(
                    fontSize: FontSizes.title,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Enter your PIN to continue'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    color: SemanticColors.of(context).muted,
                  ),
                ),
                const SizedBox(height: 26),
                PinDots(
                  length: math.max(AppLock.minPinLength, _entry.length),
                  filled: _entry.length,
                  error: _wrong,
                ),
                const SizedBox(height: 14),
                SizedBox(
                  height: 20,
                  child: lockedOut
                      ? Text(
                          'Too many wrong PINs. Try again in {seconds} seconds.'
                              .trArgs({
                                'seconds': (lockRemaining.inMilliseconds / 1000)
                                    .ceil(),
                              }),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: scheme.error,
                          ),
                        )
                      : _wrong
                      ? Text(
                          'Wrong PIN. Try again.'.tr,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: scheme.error,
                          ),
                        )
                      : null,
                ),
                const SizedBox(height: 6),
                PinPad(
                  onDigit: _append,
                  onBackspace: _backspace,
                  enabled: !_promptOpen && !_checking && !lockedOut,
                  leading: _biometricsAvailable
                      ? IconButton(
                          onPressed: _promptOpen ? null : _runBiometricPrompt,
                          tooltip: 'Use fingerprint'.tr,
                          icon: const Icon(Icons.fingerprint_rounded, size: 28),
                        )
                      : null,
                ),
                const SizedBox(height: 18),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: canSubmit ? _submit : null,
                      icon: const Icon(Icons.lock_open_rounded),
                      label: Text('Unlock'.tr),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
