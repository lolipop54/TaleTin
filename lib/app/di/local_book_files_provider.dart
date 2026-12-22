import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/drift_local_files_mode_repository.dart';
import '../../data/services/local_file_scan_cache.dart';
import '../../data/services/local_import_matcher.dart';
import '../../domain/services/local_book_files.dart';
import '../../platform/channels/android_local_book_files.dart';
import 'app_providers.dart';

final localFilesModeRepositoryProvider = Provider<LocalFilesModeRepository>(
  (ref) => DriftLocalFilesModeRepository(ref.watch(appDatabaseProvider)),
);

final localFileScanCacheProvider =
    Provider.family<LocalFileScanCache, LocalFilePurpose>(
      (ref, purpose) => LocalFileScanCache(),
    );

final localImportMatcherProvider = Provider((ref) => LocalImportMatcher());

final localBookFilesProvider = Provider<LocalBookFiles>(
  (ref) => AndroidLocalBookFiles(),
);
