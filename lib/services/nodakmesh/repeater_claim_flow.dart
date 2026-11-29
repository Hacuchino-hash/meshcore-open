import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import '../prizm/prizm_api_client.dart';

/// The longest name the firmware keeps: `NodePrefs::node_name` is 32 bytes
/// with the terminating zero (`CommonCLI.h`).
const int repeaterNameMaxBytes = 31;

/// How much of the original name stays in front of the claim code. A
/// repeater with a location set sends only the first 23 bytes of its name in
/// adverts, so 16 bytes, a space and the 6-character code always reach the
/// observers whole.
const int claimNameKeepBytes = 16;

/// Characters `set name` refuses (`isValidName` in `CommonCLI.cpp`).
final RegExp _forbiddenNameChars = RegExp(r'[\[\]\\:,?*]');

/// The temporary claim name: the first [keepBytes] bytes of [name] (whole
/// characters only, without characters the firmware refuses), a space and
/// [code]. The code is never cut.
String repeaterNameWithClaimCode(
  String name,
  String code, {
  int keepBytes = claimNameKeepBytes,
}) {
  final runes = name.replaceAll(_forbiddenNameChars, '').trim().runes;
  final kept = StringBuffer();
  var bytes = 0;
  for (final rune in runes) {
    final size = utf8.encode(String.fromCharCode(rune)).length;
    if (bytes + size > keepBytes) break;
    kept.writeCharCode(rune);
    bytes += size;
  }
  final base = kept.toString().trimRight();
  return base.isEmpty ? code : '$base $code';
}

/// The admin CLI of one repeater or room, as the claim needs it.
abstract class RepeaterCli {
  /// Sends [command] and returns the repeater's reply. Throws when the
  /// repeater doesn't answer.
  Future<String> send(String command);
}

/// Prizm's side of a mesh-proof claim, for one signed-in user.
abstract class RepeaterClaimApi {
  Future<PrizmRepeaterClaim> start(String pk);
  Future<PrizmRepeaterClaim> check(String pk);
  Future<void> cancel(String pk);
}

/// A rename that still has to be undone: written before `set name`, removed
/// once the original name is back.
class PendingNameRestore {
  final String pk;
  final String originalName;
  final String code;
  final DateTime startedAt;

  const PendingNameRestore({
    required this.pk,
    required this.originalName,
    required this.code,
    required this.startedAt,
  });

  Map<String, dynamic> toJson() => {
    'name': originalName,
    'code': code,
    'at': startedAt.millisecondsSinceEpoch,
  };

  static PendingNameRestore? fromJson(String pk, Object? json) {
    if (json is! Map || json['name'] is! String || json['at'] is! int) {
      return null;
    }
    return PendingNameRestore(
      pk: pk,
      originalName: json['name'] as String,
      code: json['code'] is String ? json['code'] as String : '',
      startedAt: DateTime.fromMillisecondsSinceEpoch(json['at'] as int),
    );
  }
}

/// Pending name restores, kept in preferences so a claim interrupted by the
/// app being closed is put right the next time the repeater is opened.
class PendingNameRestoreStore {
  static const _key = 'nodakmesh_pending_name_restore';

  final SharedPreferences _prefs;

  PendingNameRestoreStore(this._prefs);

  Map<String, dynamic> _all() {
    try {
      final decoded = jsonDecode(_prefs.getString(_key) ?? '{}');
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  PendingNameRestore? get(String pk) {
    final key = pk.toLowerCase();
    return PendingNameRestore.fromJson(key, _all()[key]);
  }

  Future<void> put(PendingNameRestore restore) {
    final all = _all()..[restore.pk.toLowerCase()] = restore.toJson();
    return _prefs.setString(_key, jsonEncode(all));
  }

  Future<void> remove(String pk) {
    final all = _all()..remove(pk.toLowerCase());
    return _prefs.setString(_key, jsonEncode(all));
  }
}

enum ClaimStep { start, readName, rename, advert, wait, restore, share }

enum ClaimStepState { pending, running, done, failed, skipped }

enum ClaimOutcome { claimed, timedOut, cancelled, failed }

/// Why a claim failed, for a plain-language message.
enum ClaimFailure {
  signedOut,
  alreadyMaintainer,
  tooManyToday,
  notRepeater,
  network,
  noReply,
  nameRejected,
  expired,
}

/// Puts [restore]'s name back and sends one advert. Returns true once the
/// repeater confirmed the name (the pending restore is then removed).
Future<bool> restoreRepeaterName({
  required RepeaterCli cli,
  required PendingNameRestoreStore store,
  required PendingNameRestore restore,
}) async {
  String? reply;
  for (var attempt = 0; attempt < 2 && reply == null; attempt++) {
    try {
      reply = await cli.send('set name ${restore.originalName}');
    } catch (e) {
      appLogger.warn('Claim: name restore got no reply: $e', tag: 'Prizm');
    }
  }
  if (reply == null || !reply.trim().toUpperCase().startsWith('OK')) {
    return false;
  }
  await store.remove(restore.pk);
  try {
    await cli.send('advert');
  } catch (e) {
    // The name is back; the next scheduled advert carries it anyway.
    appLogger.warn(
      'Claim: advert after restore got no reply: $e',
      tag: 'Prizm',
    );
  }
  return true;
}

/// The mesh-proof repeater claim, step by step:
///
/// 1. Prizm hands out a code.
/// 2. Read the repeater's name (`get name`, else the advert name).
/// 3. Put the code in the name (`set name`), after saving the original.
/// 4. Send one flood advert.
/// 5. Ask Prizm every [pollEvery] whether an observer heard it, for at most
///    [maxWait] or the code's lifetime.
/// 6. Always put the original name back and advert again: on success,
///    failure, timeout and cancel.
/// 7. On success, [onClaimed] shares the hardware.
class RepeaterClaimFlow extends ChangeNotifier {
  final String pk;

  /// The name the repeater adverts, for firmware without `get name`.
  final String fallbackName;
  final RepeaterCli cli;
  final RepeaterClaimApi api;
  final PendingNameRestoreStore store;
  final Future<bool> Function()? onClaimed;
  final Duration pollEvery;
  final Duration maxWait;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _sleep;

  RepeaterClaimFlow({
    required this.pk,
    required this.fallbackName,
    required this.cli,
    required this.api,
    required this.store,
    this.onClaimed,
    this.pollEvery = const Duration(seconds: 15),
    this.maxWait = const Duration(minutes: 5),
    DateTime Function()? now,
    Future<void> Function(Duration)? sleep,
  }) : _now = now ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed;

  final Map<ClaimStep, ClaimStepState> _steps = {
    for (final step in ClaimStep.values) step: ClaimStepState.pending,
  };
  final Completer<void> _cancelled = Completer<void>();
  bool _running = false;
  bool _disposed = false;

  String? code;
  String? originalName;
  String? claimName;
  DateTime? waitUntil;
  ClaimOutcome? outcome;
  ClaimFailure? failure;

  /// The original name could not be confirmed back; it is retried the next
  /// time the repeater is opened, or with [retryRestore].
  bool restoreFailed = false;

  /// Prizm took the claim, but sharing the hardware afterwards failed.
  bool shareFailed = false;

  ClaimStepState state(ClaimStep step) => _steps[step]!;
  bool get running => _running;
  bool get cancelRequested => _cancelled.isCompleted;

  void _set(ClaimStep step, ClaimStepState value) {
    _steps[step] = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Stops waiting; the name is still put back before [run] returns.
  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
    _notify();
  }

  Future<ClaimOutcome> run() async {
    if (_running || outcome != null) return outcome ?? ClaimOutcome.failed;
    _running = true;
    _notify();
    PendingNameRestore? restore;
    var verified = false;
    try {
      // 1. Start the claim.
      _set(ClaimStep.start, ClaimStepState.running);
      final PrizmRepeaterClaim started;
      try {
        started = await api.start(pk);
      } catch (e) {
        _set(ClaimStep.start, ClaimStepState.failed);
        return _fail(_failureFor(e));
      }
      _set(ClaimStep.start, ClaimStepState.done);
      if (started.verified) {
        verified = true;
        _skip(const [ClaimStep.readName, ClaimStep.rename, ClaimStep.advert]);
        _set(ClaimStep.wait, ClaimStepState.done);
        return await _finishClaimed(restore: null);
      }
      code = started.code;
      final expires = started.expiresAt;
      final limit = _now().add(maxWait);
      waitUntil = expires != null && expires.isBefore(limit) ? expires : limit;
      if (cancelRequested) return await _finishCancelled(null);

      // 2. Read the name. A rename left over from an interrupted claim
      // holds the real name.
      _set(ClaimStep.readName, ClaimStepState.running);
      final leftover = store.get(pk);
      originalName = leftover?.originalName ?? await _readName();
      _set(ClaimStep.readName, ClaimStepState.done);
      if (cancelRequested) return await _finishCancelled(null);

      // 3. Rename, after saving the original.
      _set(ClaimStep.rename, ClaimStepState.running);
      claimName = repeaterNameWithClaimCode(originalName!, code!);
      restore = PendingNameRestore(
        pk: pk,
        originalName: originalName!,
        code: code!,
        startedAt: _now(),
      );
      await store.put(restore);
      String? reply;
      try {
        reply = await cli.send('set name $claimName');
      } catch (e) {
        appLogger.warn('Claim: rename got no reply: $e', tag: 'Prizm');
      }
      if (reply == null) {
        _set(ClaimStep.rename, ClaimStepState.failed);
        return await _finishFailed(ClaimFailure.noReply, restore);
      }
      if (!reply.trim().toUpperCase().startsWith('OK')) {
        // Refused: the name never changed, so there is nothing to undo.
        await store.remove(pk);
        restore = null;
        _set(ClaimStep.rename, ClaimStepState.failed);
        return _fail(ClaimFailure.nameRejected);
      }
      _set(ClaimStep.rename, ClaimStepState.done);
      if (cancelRequested) return await _finishCancelled(restore);

      // 4. One advert. A lost reply doesn't mean it wasn't sent.
      _set(ClaimStep.advert, ClaimStepState.running);
      try {
        await cli.send('advert');
      } catch (e) {
        appLogger.warn('Claim: advert got no reply: $e', tag: 'Prizm');
      }
      _set(ClaimStep.advert, ClaimStepState.done);

      // 5. Wait for an observer to hear it.
      _set(ClaimStep.wait, ClaimStepState.running);
      while (!cancelRequested) {
        await Future.any([_sleep(pollEvery), _cancelled.future]);
        if (cancelRequested) break;
        try {
          final check = await api.check(pk);
          if (check.verified) {
            verified = true;
            break;
          }
          if (!check.waiting) {
            _set(ClaimStep.wait, ClaimStepState.failed);
            return await _finishFailed(ClaimFailure.expired, restore);
          }
        } on PrizmUnauthorizedException {
          _set(ClaimStep.wait, ClaimStepState.failed);
          return await _finishFailed(ClaimFailure.signedOut, restore);
        } catch (e) {
          // Keep trying; the phone may be between networks.
          appLogger.warn('Claim: check failed: $e', tag: 'Prizm');
        }
        if (!_now().isBefore(waitUntil!)) break;
        _notify(); // The sheet's time left.
      }
      if (verified) {
        _set(ClaimStep.wait, ClaimStepState.done);
        return await _finishClaimed(restore: restore);
      }
      if (cancelRequested) return await _finishCancelled(restore);
      _set(ClaimStep.wait, ClaimStepState.failed);
      return await _finishTimedOut(restore);
    } catch (e) {
      appLogger.warn('Claim failed: $e', tag: 'Prizm');
      return await _finishFailed(ClaimFailure.network, restore);
    } finally {
      _running = false;
      _notify();
    }
  }

  Future<String> _readName() async {
    try {
      final reply = (await cli.send('get name')).trim();
      if (reply.startsWith('>')) {
        final name = reply.substring(1).trim();
        if (name.isNotEmpty) return name;
      }
    } catch (e) {
      appLogger.warn('Claim: get name got no reply: $e', tag: 'Prizm');
    }
    return fallbackName;
  }

  void _skip(List<ClaimStep> steps) {
    for (final step in steps) {
      _steps[step] = ClaimStepState.skipped;
    }
    _notify();
  }

  ClaimOutcome _fail(ClaimFailure reason) {
    failure = reason;
    outcome = ClaimOutcome.failed;
    _skipPending();
    return ClaimOutcome.failed;
  }

  void _skipPending() {
    for (final step in ClaimStep.values) {
      if (_steps[step] == ClaimStepState.pending) {
        _steps[step] = ClaimStepState.skipped;
      }
    }
    _notify();
  }

  static ClaimFailure _failureFor(Object e) {
    if (e is PrizmUnauthorizedException) return ClaimFailure.signedOut;
    if (e is PrizmApiException) {
      switch (e.statusCode) {
        case 409:
          return ClaimFailure.alreadyMaintainer;
        case 429:
          return ClaimFailure.tooManyToday;
        case 400:
          return ClaimFailure.notRepeater;
      }
    }
    return ClaimFailure.network;
  }

  /// Step 6, whatever happened before it.
  Future<void> _restore(PendingNameRestore? restore) async {
    if (restore == null) {
      if (state(ClaimStep.restore) == ClaimStepState.pending) {
        _set(ClaimStep.restore, ClaimStepState.skipped);
      }
      return;
    }
    _set(ClaimStep.restore, ClaimStepState.running);
    final ok = await restoreRepeaterName(
      cli: cli,
      store: store,
      restore: restore,
    );
    restoreFailed = !ok;
    _set(ClaimStep.restore, ok ? ClaimStepState.done : ClaimStepState.failed);
  }

  /// Puts the name back after [restoreFailed]. True once it is back.
  Future<bool> retryRestore() async {
    final restore = store.get(pk);
    if (restore == null) {
      restoreFailed = false;
      _set(ClaimStep.restore, ClaimStepState.done);
      return true;
    }
    await _restore(restore);
    return !restoreFailed;
  }

  Future<ClaimOutcome> _finishClaimed({
    required PendingNameRestore? restore,
  }) async {
    await _restore(restore);
    _set(ClaimStep.share, ClaimStepState.running);
    var shared = false;
    try {
      shared = await onClaimed?.call() ?? true;
    } catch (e) {
      appLogger.warn('Claim: sharing the hardware failed: $e', tag: 'Prizm');
    }
    shareFailed = !shared;
    _set(ClaimStep.share, shared ? ClaimStepState.done : ClaimStepState.failed);
    outcome = ClaimOutcome.claimed;
    return ClaimOutcome.claimed;
  }

  Future<ClaimOutcome> _finishFailed(
    ClaimFailure reason,
    PendingNameRestore? restore,
  ) async {
    await _restore(restore);
    return _fail(reason);
  }

  /// The code stays open on Prizm: an observer that uploads late can still
  /// verify it, and trying again reuses it.
  Future<ClaimOutcome> _finishTimedOut(PendingNameRestore? restore) async {
    await _restore(restore);
    if (await _lateCheck()) return _finishClaimed(restore: null);
    outcome = ClaimOutcome.timedOut;
    _skipPending();
    return ClaimOutcome.timedOut;
  }

  Future<ClaimOutcome> _finishCancelled(PendingNameRestore? restore) async {
    for (final step in ClaimStep.values) {
      if (_steps[step] == ClaimStepState.running) {
        _steps[step] = ClaimStepState.skipped;
      }
    }
    await _restore(restore);
    if (code != null) {
      // Cancelling on Prizm also ends maintainership, so look first.
      if (await _lateCheck()) return _finishClaimed(restore: null);
      try {
        await api.cancel(pk);
      } catch (e) {
        appLogger.warn('Claim: cancel on Prizm failed: $e', tag: 'Prizm');
      }
    }
    outcome = ClaimOutcome.cancelled;
    _skipPending();
    return ClaimOutcome.cancelled;
  }

  Future<bool> _lateCheck() async {
    try {
      final check = await api.check(pk);
      if (check.verified) {
        _set(ClaimStep.wait, ClaimStepState.done);
        return true;
      }
    } catch (_) {}
    return false;
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    super.dispose();
  }
}
