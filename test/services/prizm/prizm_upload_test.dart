import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue.dart';
import 'package:meshcore_open/services/prizm/prizm_upload_queue_io.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final pk = 'ab' * 32;
  final t0 = DateTime.utc(2026, 11, 27, 18);

  Future<MemoryPrizmUploadQueue> filled(int n) async {
    final queue = MemoryPrizmUploadQueue();
    for (var i = 0; i < n; i++) {
      await queue.add(pk, t0.add(Duration(seconds: i)), '{"i":$i}');
    }
    return queue;
  }

  test('topics use the lowercase key', () {
    expect(
      prizmPacketsTopic('AB' * 32),
      'meshcore/client/${'ab' * 32}/packets',
    );
    expect(prizmRfTopic('AB' * 32), 'meshcore/client/${'ab' * 32}/rf');
  });

  test('drains oldest first in batches and deletes only acked rows', () async {
    final queue = await filled(450);
    final messages = <(String, Map<String, dynamic>)>[];
    final sent = await prizmDrainQueue(
      queue: queue,
      pk: pk,
      origin: 'Josh',
      publish: (topic, payload) async {
        messages.add((topic, jsonDecode(payload) as Map<String, dynamic>));
        return true;
      },
    );
    expect(sent, 450);
    expect(await queue.count(), 0);
    expect(messages.map((m) => (m.$2['records'] as List).length), [
      200,
      200,
      50,
    ]);
    expect(messages.first.$1, 'meshcore/client/$pk/packets');
    expect(messages.first.$2['origin'], 'Josh');
    expect(messages.first.$2['origin_id'], pk);
    expect(messages.first.$2['direction'], 'rx');
    expect((messages.first.$2['records'] as List).first, {'i': 0});
  });

  test('a batch that is not acknowledged stays queued for later', () async {
    final queue = await filled(250);
    var calls = 0;
    final sent = await prizmDrainQueue(
      queue: queue,
      pk: pk,
      origin: 'Josh',
      publish: (_, _) async => ++calls == 1,
    );
    expect(sent, 200);
    expect(await queue.count(), 50);
    final rest = await queue.oldest(pk, 10);
    expect(rest.first.json, '{"i":200}');
  });

  test('never more than 500 records in one message', () async {
    final queue = await filled(600);
    final sizes = <int>[];
    await prizmDrainQueue(
      queue: queue,
      pk: pk,
      origin: 'x',
      batchSize: 500,
      publish: (_, payload) async {
        sizes.add((jsonDecode(payload)['records'] as List).length);
        return true;
      },
    );
    expect(sizes, [500, 100]);
  });

  test('pruning drops records older than 7 days', () async {
    final queue = MemoryPrizmUploadQueue();
    await queue.add(pk, t0.subtract(const Duration(days: 8)), '{}');
    await queue.add(pk, t0, '{}');
    await queue.prune(t0);
    expect(await queue.count(), 1);
  });

  test('the SQLite queue keeps rows across reopening', () async {
    sqfliteFfiInit();
    final path = inMemoryDatabasePath;
    final queue = await SqlitePrizmUploadQueue.open(
      path,
      factory: databaseFactoryFfi,
    );
    await queue.add(pk, t0, '{"a":1}');
    await queue.add('cd' * 32, t0, '{"b":2}');
    await queue.add(pk, t0, '{"a":2}');
    final rows = await queue.oldest(pk, 10);
    expect(rows.map((r) => r.json), ['{"a":1}', '{"a":2}']);
    await queue.remove([rows.first.id]);
    expect(await queue.count(), 2);
    await queue.add(pk, t0.subtract(const Duration(days: 9)), '{"old":1}');
    await queue.prune(t0);
    expect(await queue.count(), 2);
    await queue.clear();
    expect(await queue.count(), 0);
  });
}
