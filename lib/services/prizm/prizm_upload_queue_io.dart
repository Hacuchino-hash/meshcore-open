import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' as sqlite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

import 'prizm_upload_queue.dart';

Future<PrizmUploadQueue> openPrizmUploadQueue() async {
  final directory = await getApplicationSupportDirectory();
  final desktop = Platform.isLinux || Platform.isWindows;
  if (desktop) ffi.sqfliteFfiInit();
  return SqlitePrizmUploadQueue.open(
    '${directory.path}${Platform.pathSeparator}prizm_queue_v1.db',
    factory: desktop ? ffi.databaseFactoryFfi : sqlite.databaseFactory,
  );
}

class SqlitePrizmUploadQueue extends PrizmUploadQueue {
  SqlitePrizmUploadQueue._(this._db);

  final sqlite.Database _db;

  static Future<SqlitePrizmUploadQueue> open(
    String path, {
    required sqlite.DatabaseFactory factory,
  }) async {
    final db = await factory.openDatabase(
      path,
      options: sqlite.OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute(
            'CREATE TABLE records (id INTEGER PRIMARY KEY AUTOINCREMENT, '
            'pk TEXT NOT NULL, heard_ms INTEGER NOT NULL, json TEXT NOT NULL)',
          );
          await db.execute('CREATE INDEX records_pk ON records (pk, id)');
        },
      ),
    );
    return SqlitePrizmUploadQueue._(db);
  }

  @override
  Future<void> add(String pk, DateTime heardAt, String json) => _db.insert(
    'records',
    {'pk': pk, 'heard_ms': heardAt.millisecondsSinceEpoch, 'json': json},
  );

  @override
  Future<List<PrizmQueuedRecord>> oldest(String pk, int limit) async {
    final rows = await _db.query(
      'records',
      columns: ['id', 'pk', 'json'],
      where: 'pk = ?',
      whereArgs: [pk],
      orderBy: 'id',
      limit: limit,
    );
    return [
      for (final r in rows)
        PrizmQueuedRecord(
          r['id']! as int,
          r['pk']! as String,
          r['json']! as String,
        ),
    ];
  }

  @override
  Future<void> remove(Iterable<int> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    await _db.delete(
      'records',
      where: 'id IN (${List.filled(list.length, '?').join(',')})',
      whereArgs: list,
    );
  }

  @override
  Future<int> count() async =>
      sqlite.Sqflite.firstIntValue(
        await _db.rawQuery('SELECT COUNT(*) FROM records'),
      ) ??
      0;

  @override
  Future<void> prune(DateTime now) async {
    final cutoff = now.subtract(PrizmUploadQueue.maxAge);
    await _db.delete(
      'records',
      where: 'heard_ms < ?',
      whereArgs: [cutoff.millisecondsSinceEpoch],
    );
    await _db.rawDelete(
      'DELETE FROM records WHERE id NOT IN '
      '(SELECT id FROM records ORDER BY id DESC LIMIT ?)',
      [PrizmUploadQueue.maxRecords],
    );
  }

  @override
  Future<void> clear() => _db.delete('records');
}
