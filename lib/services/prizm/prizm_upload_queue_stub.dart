import 'prizm_upload_queue.dart';

Future<PrizmUploadQueue> openPrizmUploadQueue() async =>
    MemoryPrizmUploadQueue();
