/// 内置分组不占普通分组的排序位置，也不依赖可编辑的显示名称。
const privateGroupId = 'taletin:private';
const defaultPrivateGroup = BookGroup(id: privateGroupId, name: '隐私分组');

bool sameShelfScope(String? a, String? b) =>
    (a == privateGroupId) == (b == privateGroupId);

/// 未分组由 books.groupId == null 表示。
class BookGroup {
  const BookGroup({
    required this.id,
    required this.name,
    this.hidden = false,
    this.hideTabIcon = false,
  });
  final bool hidden;

  /// 只影响书架标签，管理面板仍显示锁头。
  final bool hideTabIcon;
  bool get isPrivate => id == privateGroupId;
  final String id;
  final String name;
}
