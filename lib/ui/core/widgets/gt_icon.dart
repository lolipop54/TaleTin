import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// assets/icons 下的 SVG 图标名（24×24，轮廓图标默认线宽 1.75）。
/// 通过 [GtIcon] 渲染并用主题色覆盖 currentColor。
/// 只登记当前界面使用的图标；删除素材时同步移除对应常量。
abstract final class GtIcons {
  static const arrowBack = 'arrow-back';
  static const arrowUp = 'arrow-up';
  static const chevronDown = 'chevron-down';
  static const chevronLeft = 'chevron-left';
  static const chevronRight = 'chevron-right';
  static const close = 'close';
  static const check = 'check';
  static const shelfCheck = 'shelf-check';
  static const checkCircle = 'check-circle';
  static const circle = 'circle';
  static const search = 'search';
  static const grid = 'grid';
  static const list = 'list';
  static const spineShelf = 'spine-shelf';
  static const moreVertical = 'more-vertical';
  // 主导航与书架
  static const settings = 'settings';
  static const folderPlus = 'folder-plus';
  static const folder = 'folder';
  static const groupLock = 'group-lock';
  // 笔杆两条斜线靠得近，分组栏的铅笔用 1.40dp 描边，锁头保留约 1.60dp。
  static const shelfPencil = 'shelf-pencil';
  static const shelfGroupLock = 'shelf-group-lock';
  static const groupFolder = 'group-folder';
  static const inbox = 'group-inbox';
  static const backspace = 'group-backspace';
  static const eye = 'group-eye';
  static const eyeOff = 'group-hide';
  static const plus = 'group-plus';
  static const biometric = 'group-bio';
  static const folderInput = 'folder-input';
  static const filter = 'filter';
  static const checkbox = 'checkbox';
  static const checkboxSelected = 'checkbox-selected';
  static const selectAll = 'select-all';
  static const deselectAll = 'deselect-all';
  static const customCover = 'custom-cover';
  static const bookDetails = 'book-details';
  static const folderUp = 'folder-up';
  static const caretDown = 'caret-down';
  static const bookmark = 'bookmark';
  static const pencil = 'pencil';
  static const pin = 'pin';
  static const pinOff = 'pin-off';
  static const toc = 'toc';
  // 阅读控制
  static const bookmarkFilled = 'bookmark-filled';
  static const readerSearch = 'reader-search';
  static const brightness = 'brightness';
  static const headphones = 'headphones';
  static const autoRead = 'auto-read';
  static const cycle = 'cycle';
  static const documentCheck = 'document-check';
  // 播放与听书
  static const play = 'play';
  static const pause = 'pause';
  static const skipPrevious = 'skip-previous';
  static const skipNext = 'skip-next';
  // 设置与数据
  static const palette = 'palette';
  static const documentText = 'document-text';
  // 导入与状态
  static const alertCircle = 'alert-circle';
  static const lock = 'lock';
  // 在线连接。按钮为 22dp，列表为 24dp，两种素材按显示尺寸补偿到 1.75dp 描边。
  static const cloudAdd = 'cloud-add';
  static const cloudBack = 'cloud-back';
  static const cloudBook = 'cloud-book';
  static const cloudChevron = 'cloud-chevron';
  static const cloudClose = 'cloud-close';
  static const cloudDownload = 'cloud-download';
  static const cloudDownloadSmall = 'cloud-download-small';
  static const cloudDrive = 'cloud-drive';
  static const cloudEdit = 'cloud-edit';
  static const cloudFolder = 'cloud-folder';
  static const cloudImage = 'cloud-image';
  static const cloudPerson = 'cloud-person';
  static const cloudRefresh = 'cloud-refresh';
  static const cloudServer = 'cloud-server';
  static const cloudStar = 'cloud-star';
  static const cloudStarFilled = 'cloud-star-filled';
  // 选文、笔记与成就
  static const copy = 'copy';
  static const lookup = 'lookup';
  static const thought = 'thought';
  static const note = 'note';
  static const highlight = 'highlight';
  static const trash = 'trash';
  static const reorder = 'reorder';
  static const openBook = 'open-book';
}

/// 项目 SVG 图标：对应 `assets/icons/<name>.svg`。
/// 颜色通过 colorFilter 覆盖 SVG 的 currentColor。
class GtIcon extends StatelessWidget {
  const GtIcon(this.name, {super.key, this.size = 24, this.color});

  final String name;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      'assets/icons/$name.svg',
      width: size,
      height: size,
      fit: BoxFit.contain,
      colorFilter: color == null
          ? null
          : ColorFilter.mode(color!, BlendMode.srcIn),
    );
  }
}
