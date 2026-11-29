import 'prizm_wire.dart';
import 'prizm_upload_queue_stub.dart'
    if (dart.library.io) 'prizm_upload_queue_io.dart'
    as platform;

class PrizmQueuedRecord {
  final int id;
  final String pk;
  final String json;

  const PrizmQueuedRecord(this.id, this.pk, this.json);
}

/// Records waiting for the broker's acknowledgement. Every record is written
/// here when it is heard and deleted only after its batch is acknowledged, so
/// nothing is lost to a dropped connection or a restart. Records keep the
/// time they were heard, so a late batch still places them correctly.
abstract class PrizmUploadQueue {
  /// At most this many records are kept; the oldest go first.
  static const int maxRecords = 50000;

  /// Older records are dropped (the server ignores data over 30 days old).
  static const Duration maxAge = Duration(days: 7);

  Future<void> add(String pk, DateTime heardAt, String json);

  /// The oldest [limit] records of [pk].
  Future<List<PrizmQueuedRecord>> oldest(String pk, int limit);
  Future<void> remove(Iterable<int> ids);
  Future<int> count();
  Future<void> prune(DateTime now);
  Future<void> clear();

  /// SQLite on native platforms, memory on the web.
  static Future<PrizmUploadQueue> open() async {
    try {
      return await platform.openPrizmUploadQueue();
    } catch (_) {
      return MemoryPrizmUploadQueue();
    }
  }
}

/// The packets topic of node [pk].
String prizmPacketsTopic(String pk) =>
    'meshcore/client/${pk.toLowerCase()}/packets';

/// The RF sample topic of node [pk].
String prizmRfTopic(String pk) => 'meshcore/client/${pk.toLowerCase()}/rf';

/// Sends [pk]'s queued records oldest first, [batchSize] per message, until
/// the queue is empty, a publish is not acknowledged, or [maxBatches] went
/// out. A batch is deleted only after its acknowledgement, so a failed one
/// is sent again on the next drain. Returns how many records were sent.
Future<int> prizmDrainQueue({
  required PrizmUploadQueue queue,
  required String pk,
  required String origin,
  required Future<bool> Function(String topic, String payload) publish,
  int batchSize = 200,
  int maxBatches = 50,
}) async {
  assert(batchSize > 0 && batchSize <= prizmMaxBatchRecords);
  var sent = 0;
  for (var i = 0; i < maxBatches; i++) {
    final rows = await queue.oldest(pk, batchSize);
    if (rows.isEmpty) break;
    final payload = prizmBatchJson(
      origin: origin,
      originId: pk,
      records: [for (final r in rows) r.json],
    );
    if (!await publish(prizmPacketsTopic(pk), payload)) break;
    await queue.remove(rows.map((r) => r.id));
    sent += rows.length;
  }
  return sent;
}

class MemoryPrizmUploadQueue extends PrizmUploadQueue {
  final List<(int, String, DateTime, String)> _rows = [];
  int _nextId = 1;

  @override
  Future<void> add(String pk, DateTime heardAt, String json) async {
    _rows.add((_nextId++, pk, heardAt, json));
    if (_rows.length > PrizmUploadQueue.maxRecords) _rows.removeAt(0);
  }

  @override
  Future<List<PrizmQueuedRecord>> oldest(String pk, int limit) async => [
    for (final row in _rows.where((r) => r.$2 == pk).take(limit))
      PrizmQueuedRecord(row.$1, row.$2, row.$4),
  ];

  @override
  Future<void> remove(Iterable<int> ids) async {
    final set = ids.toSet();
    _rows.removeWhere((r) => set.contains(r.$1));
  }

  @override
  Future<int> count() async => _rows.length;

  @override
  Future<void> prune(DateTime now) async {
    final cutoff = now.subtract(PrizmUploadQueue.maxAge);
    _rows.removeWhere((r) => r.$3.isBefore(cutoff));
  }

  @override
  Future<void> clear() async => _rows.clear();
}
