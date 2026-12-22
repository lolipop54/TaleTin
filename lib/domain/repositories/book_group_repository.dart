import '../models/book_group.dart';

abstract interface class BookGroupRepository {
  Future<List<BookGroup>> load();
  Future<BookGroup> privateGroup();
  Future<BookGroup> setPrivateHidden(bool hidden);
  Stream<List<BookGroup>> watch();
  Future<BookGroup> create(String name);
  Future<BookGroup> rename(String id, String name, {bool? hideTabIcon});
  Future<void> delete(String id);
  Future<void> reorder(List<String> ids);
  Future<void> moveBooks(
    Set<String> bookIds,
    String? groupId, {
    bool fromPrivate = false,
  });
}
