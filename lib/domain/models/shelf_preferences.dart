import 'shelf_sort.dart';

enum ShelfLayout { grid, list, spine }

class ShelfPreferences {
  const ShelfPreferences({
    this.sort = ShelfSort.title,
    this.layout = ShelfLayout.grid,
  });
  final ShelfSort sort;
  final ShelfLayout layout;
  bool get gridView => layout == ShelfLayout.grid;
  ShelfPreferences copyWith({ShelfSort? sort, ShelfLayout? layout}) =>
      ShelfPreferences(sort: sort ?? this.sort, layout: layout ?? this.layout);
}
