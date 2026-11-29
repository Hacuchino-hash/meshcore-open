import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/nodakmesh/repeater_claim_flow.dart';
import 'package:meshcore_open/services/prizm/prizm_api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _pk = 'ab' * 32;

/// A repeater CLI that keeps a name, answers like the firmware, and can be
/// told to stay silent for some commands.
class FakeCli implements RepeaterCli {
  String name;
  final List<String> sent = [];
  final Set<String> silent = {};
  bool getNameUnsupported = false;
  bool refuseRename = false;
  void Function(String command)? onSend;

  FakeCli(this.name);

  @override
  Future<String> send(String command) async {
    sent.add(command);
    onSend?.call(command);
    final verb = command.split(' ').take(2).join(' ');
    if (silent.contains(verb) || silent.contains(command)) {
      throw Exception('Command timeout after 5 seconds');
    }
    if (command == 'get name') {
      return getNameUnsupported ? '??: name' : '> $name';
    }
    if (command.startsWith('set name ')) {
      if (refuseRename) return 'Error, bad chars';
      name = command.substring(9);
      return 'OK';
    }
    if (command == 'advert') return 'OK - Advert sent';
    return 'Unknown command';
  }
}

/// Prizm's claim routes: answers [checks] in order, then keeps the last.
class FakeClaimApi implements RepeaterClaimApi {
  Object? startError;
  List<Object> checks;
  int checkCount = 0;
  int cancelCount = 0;

  FakeClaimApi({List<Object>? checks})
    : checks =
          checks ??
          const [PrizmRepeaterClaim(code: 'PZ7K3Q', status: 'waiting')];

  @override
  Future<PrizmRepeaterClaim> start(String pk) async {
    if (startError != null) throw startError!;
    return PrizmRepeaterClaim(
      code: 'PZ7K3Q',
      status: 'waiting',
      expiresAt: DateTime(2026, 11, 30, 12),
    );
  }

  @override
  Future<PrizmRepeaterClaim> check(String pk) async {
    final answer =
        checks[checkCount < checks.length ? checkCount : checks.length - 1];
    checkCount++;
    if (answer is PrizmRepeaterClaim) return answer;
    throw answer;
  }

  @override
  Future<void> cancel(String pk) async => cancelCount++;
}

const _waiting = PrizmRepeaterClaim(code: 'PZ7K3Q', status: 'waiting');
const _verified = PrizmRepeaterClaim(status: 'verified');

void main() {
  late PendingNameRestoreStore store;
  late DateTime clock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = PendingNameRestoreStore(await SharedPreferences.getInstance());
    clock = DateTime(2026, 11, 29, 12);
  });

  RepeaterClaimFlow flow(
    FakeCli cli,
    FakeClaimApi api, {
    Future<bool> Function()? onClaimed,
    Future<void> Function(Duration)? sleep,
  }) => RepeaterClaimFlow(
    pk: _pk,
    fallbackName: 'Advert Name',
    cli: cli,
    api: api,
    store: store,
    onClaimed: onClaimed,
    now: () => clock,
    // Each poll interval passes instantly on the fake clock.
    sleep:
        sleep ??
        (d) async {
          clock = clock.add(d);
        },
  );

  group('claim name', () {
    test('keeps the first 16 bytes, a space and the code', () {
      expect(repeaterNameWithClaimCode('Fargo', 'PZ7K3Q'), 'Fargo PZ7K3Q');
      expect(
        repeaterNameWithClaimCode('Fargo Water Tower North', 'PZ7K3Q'),
        'Fargo Water Towe PZ7K3Q',
      );
      final long = repeaterNameWithClaimCode('A' * 40, 'PZ7K3Q');
      expect(utf8.encode(long).length, 23);
      expect(long, endsWith(' PZ7K3Q'));
    });

    test('never splits a character and never cuts the code', () {
      // Each snowflake is 3 bytes: five fit in 16, the sixth would not.
      final name = repeaterNameWithClaimCode('❄❄❄❄❄❄❄❄', 'PZ7K3Q');
      expect(name, '❄❄❄❄❄ PZ7K3Q');
      expect(utf8.encode(name).length, lessThanOrEqualTo(23));
    });

    test('drops trailing spaces and characters the firmware refuses', () {
      expect(
        repeaterNameWithClaimCode('ND [1], N?', 'PZ7K3Q'),
        'ND 1 N PZ7K3Q',
      );
      expect(
        repeaterNameWithClaimCode('Fargo Water     X', 'PZ7K3Q'),
        'Fargo Water PZ7K3Q',
      );
      expect(repeaterNameWithClaimCode('', 'PZ7K3Q'), 'PZ7K3Q');
      expect(repeaterNameWithClaimCode('***', 'PZ7K3Q'), 'PZ7K3Q');
    });
  });

  test('success: rename, advert, wait, restore, share', () async {
    final cli = FakeCli('Fargo Tower');
    final api = FakeClaimApi(checks: const [_waiting, _verified]);
    var shared = false;
    final f = flow(
      cli,
      api,
      onClaimed: () async {
        shared = true;
        return true;
      },
    );
    expect(await f.run(), ClaimOutcome.claimed);
    expect(cli.sent, [
      'get name',
      'set name Fargo Tower PZ7K3Q',
      'advert',
      'set name Fargo Tower',
      'advert',
    ]);
    expect(cli.name, 'Fargo Tower');
    expect(shared, isTrue);
    expect(store.get(_pk), isNull);
    for (final step in ClaimStep.values) {
      expect(f.state(step), ClaimStepState.done, reason: '$step');
    }
  });

  test('the original name is saved before the rename', () async {
    final cli = FakeCli('Fargo Tower');
    PendingNameRestore? savedAtRename;
    cli.onSend = (command) {
      if (command.contains('PZ7K3Q')) savedAtRename = store.get(_pk);
    };
    await flow(cli, FakeClaimApi(checks: const [_verified])).run();
    expect(savedAtRename?.originalName, 'Fargo Tower');
    expect(savedAtRename?.code, 'PZ7K3Q');
  });

  test('falls back to the advert name without get name', () async {
    final cli = FakeCli('ignored')..getNameUnsupported = true;
    final f = flow(cli, FakeClaimApi(checks: const [_verified]));
    await f.run();
    expect(f.originalName, 'Advert Name');
    expect(cli.sent, contains('set name Advert Name PZ7K3Q'));
    expect(cli.sent[cli.sent.length - 2], 'set name Advert Name');
  });

  test('timeout: puts the name back and leaves the code open', () async {
    final cli = FakeCli('Tower');
    final api = FakeClaimApi(checks: const [_waiting]);
    final f = flow(cli, api);
    expect(await f.run(), ClaimOutcome.timedOut);
    expect(cli.name, 'Tower');
    expect(cli.sent.last, 'advert');
    expect(api.cancelCount, 0);
    // 5 minutes at 15 s, plus one last look after the restore.
    expect(api.checkCount, 21);
    expect(store.get(_pk), isNull);
  });

  test('waits no longer than the code lives', () async {
    final cli = FakeCli('Tower');
    final api = _ShortLivedApi();
    await flow(cli, api).run();
    // 1 minute at 15 s, plus the last look.
    expect(api.checkCount, 5);
  });

  test('cancel while waiting: restores, then cancels on Prizm', () async {
    final cli = FakeCli('Tower');
    final api = FakeClaimApi(checks: const [_waiting]);
    final ticks = Completer<void>();
    late RepeaterClaimFlow f;
    f = flow(
      cli,
      api,
      sleep: (d) {
        if (!ticks.isCompleted) {
          ticks.complete();
          f.cancel();
        }
        return Completer<void>().future; // never wakes by itself
      },
    );
    expect(await f.run(), ClaimOutcome.cancelled);
    expect(f.state(ClaimStep.wait), ClaimStepState.skipped);
    expect(f.state(ClaimStep.restore), ClaimStepState.done);
    expect(cli.name, 'Tower');
    expect(cli.sent.sublist(cli.sent.length - 2), ['set name Tower', 'advert']);
    expect(api.cancelCount, 1);
    expect(store.get(_pk), isNull);
  });

  test('cancel after Prizm already verified keeps the claim', () async {
    final cli = FakeCli('Tower');
    // Waiting during the loop; verified by the time of the last look.
    final api = FakeClaimApi(checks: const [_verified]);
    late RepeaterClaimFlow f;
    f = flow(
      cli,
      api,
      sleep: (d) {
        f.cancel();
        return Completer<void>().future;
      },
    );
    expect(await f.run(), ClaimOutcome.claimed);
    expect(api.cancelCount, 0);
    expect(cli.name, 'Tower');
  });

  test('sign-in lost while waiting: still restores', () async {
    final cli = FakeCli('Tower');
    final api = FakeClaimApi(
      checks: const [_waiting, PrizmUnauthorizedException()],
    );
    final f = flow(cli, api);
    expect(await f.run(), ClaimOutcome.failed);
    expect(f.failure, ClaimFailure.signedOut);
    expect(cli.name, 'Tower');
    expect(f.state(ClaimStep.restore), ClaimStepState.done);
  });

  test('network errors while waiting keep polling', () async {
    final cli = FakeCli('Tower');
    final api = FakeClaimApi(
      checks: [const PrizmApiException(502, null), _waiting, _verified],
    );
    expect(await flow(cli, api).run(), ClaimOutcome.claimed);
    expect(cli.name, 'Tower');
  });

  test('a claim that disappears is reported as expired', () async {
    final cli = FakeCli('Tower');
    final api = FakeClaimApi(
      checks: const [PrizmRepeaterClaim(status: 'none')],
    );
    final f = flow(cli, api);
    expect(await f.run(), ClaimOutcome.failed);
    expect(f.failure, ClaimFailure.expired);
    expect(cli.name, 'Tower');
  });

  test('a rename without a reply is undone anyway', () async {
    final cli = FakeCli('Tower')..silent.add('set name Tower PZ7K3Q');
    final f = flow(cli, FakeClaimApi());
    expect(await f.run(), ClaimOutcome.failed);
    expect(f.failure, ClaimFailure.noReply);
    expect(cli.sent, contains('set name Tower'));
    expect(store.get(_pk), isNull);
  });

  test('a refused rename has nothing to undo', () async {
    final cli = FakeCli('Tower')..refuseRename = true;
    final f = flow(cli, FakeClaimApi());
    expect(await f.run(), ClaimOutcome.failed);
    expect(f.failure, ClaimFailure.nameRejected);
    expect(cli.sent.where((c) => c.startsWith('set name')).length, 1);
    expect(f.state(ClaimStep.restore), ClaimStepState.skipped);
    expect(store.get(_pk), isNull);
  });

  test('Prizm errors before the rename never touch the repeater', () async {
    for (final (error, failure) in [
      (const PrizmApiException(409, 'x'), ClaimFailure.alreadyMaintainer),
      (const PrizmApiException(429, 'x'), ClaimFailure.tooManyToday),
      (const PrizmApiException(400, 'x'), ClaimFailure.notRepeater),
      (const PrizmUnauthorizedException(), ClaimFailure.signedOut),
      (Exception('offline'), ClaimFailure.network),
    ]) {
      final cli = FakeCli('Tower');
      final api = FakeClaimApi()..startError = error;
      final f = flow(cli, api);
      expect(await f.run(), ClaimOutcome.failed);
      expect(f.failure, failure);
      expect(cli.sent, isEmpty);
    }
  });

  test('a restore that gets no reply is kept for next time', () async {
    final cli = FakeCli('Tower')..silent.add('set name Tower');
    final f = flow(cli, FakeClaimApi(checks: const [_verified]));
    expect(await f.run(), ClaimOutcome.claimed);
    expect(f.restoreFailed, isTrue);
    expect(store.get(_pk)?.originalName, 'Tower');

    cli.silent.clear();
    expect(await f.retryRestore(), isTrue);
    expect(cli.name, 'Tower');
    expect(store.get(_pk), isNull);
  });

  test('app restart: the saved original name is put back', () async {
    // The app was killed while the code was in the name.
    final cli = FakeCli('Tower PZ7K3Q');
    await store.put(
      PendingNameRestore(
        pk: _pk,
        originalName: 'Tower',
        code: 'PZ7K3Q',
        startedAt: clock,
      ),
    );
    // A fresh store, as after a restart.
    final reopened = PendingNameRestoreStore(
      await SharedPreferences.getInstance(),
    );
    final pending = reopened.get(_pk)!;
    expect(
      await restoreRepeaterName(cli: cli, store: reopened, restore: pending),
      isTrue,
    );
    expect(cli.name, 'Tower');
    expect(cli.sent, ['set name Tower', 'advert']);
    expect(reopened.get(_pk), isNull);
  });

  test(
    'a new claim after a crash uses the saved name, not the coded one',
    () async {
      final cli = FakeCli('Tower PZ7K3Q');
      await store.put(
        PendingNameRestore(
          pk: _pk,
          originalName: 'Tower',
          code: 'PZ7K3Q',
          startedAt: clock,
        ),
      );
      final f = flow(cli, FakeClaimApi(checks: const [_verified]));
      await f.run();
      expect(f.originalName, 'Tower');
      expect(cli.sent.first, 'set name Tower PZ7K3Q');
      expect(cli.name, 'Tower');
    },
  );

  test('a failed hardware share still counts as claimed', () async {
    final cli = FakeCli('Tower');
    final f = flow(
      cli,
      FakeClaimApi(checks: const [_verified]),
      onClaimed: () async => throw const PrizmApiException(403, 'no'),
    );
    expect(await f.run(), ClaimOutcome.claimed);
    expect(f.shareFailed, isTrue);
    expect(f.state(ClaimStep.share), ClaimStepState.failed);
  });
}

class _ShortLivedApi extends FakeClaimApi {
  @override
  Future<PrizmRepeaterClaim> start(String pk) async => PrizmRepeaterClaim(
    code: 'PZ7K3Q',
    status: 'waiting',
    expiresAt: DateTime(2026, 11, 29, 12, 1),
  );
}
