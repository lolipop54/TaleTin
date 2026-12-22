import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/drift_book_group_repository.dart';
import '../../data/repositories/private_password.dart';
import '../../domain/models/book_group.dart';
import '../../domain/repositories/book_group_repository.dart';
import 'app_providers.dart';

final privatePasswordProvider = Provider(
  (ref) => PrivatePassword(
    ref.watch(appDatabaseProvider),
    ref.watch(libraryRootPathProvider),
  ),
);

final bookGroupRepositoryProvider = Provider<BookGroupRepository>(
  (ref) => DriftBookGroupRepository(ref.watch(appDatabaseProvider)),
);
final bookGroupsProvider = StreamProvider<List<BookGroup>>((ref) {
  final repository = ref.watch(bookGroupRepositoryProvider);
  return repository.watch().asyncMap(
    (groups) async => [...groups, await repository.privateGroup()],
  );
});
