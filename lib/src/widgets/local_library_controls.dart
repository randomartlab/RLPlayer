import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/search_advanced.dart';
import '../providers/library_provider.dart';
import '../utils/ui_tokens.dart';

const List<(WorkSortBy, String)> _localSortOptions = [
  (WorkSortBy.title, '标题'),
  (WorkSortBy.addedAt, '添加时间'),
  (WorkSortBy.rjCode, '作品号'),
  (WorkSortBy.netRelease, '发行日期'),
  (WorkSortBy.duration, '总时长'),
  (WorkSortBy.trackCount, '音轨数'),
  (WorkSortBy.netRating, '评分'),
  (WorkSortBy.netDlCount, '销量'),
  (WorkSortBy.netRateCount, '评价量'),
];

/// 本地库排序按钮（主本地库 + 我的本地库 + 识别整理共用）。
class LocalLibrarySortButton extends StatelessWidget {
  const LocalLibrarySortButton({super.key});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    return PopupMenuButton<WorkSortBy>(
      tooltip: '排序',
      initialValue: library.sortBy,
      onSelected: (v) async {
        if (v.needsNetMeta) await library.warmNetMetas();
        await library.setSortBy(v);
      },
      itemBuilder: (_) => [
        for (final (value, label) in _localSortOptions)
          PopupMenuItem(value: value, child: Text(label)),
      ],
      icon: const Icon(Icons.sort_rounded, size: 20),
    );
  }
}

/// 本地库筛选按钮：带生效条件数量角标，打开统一筛选面板。
class LocalLibraryFilterButton extends StatelessWidget {
  const LocalLibraryFilterButton({super.key});

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final count = library.activeFilterCount;
    return IconButton(
      tooltip: '筛选',
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text('$count'),
        child: const Icon(Icons.filter_alt_outlined),
      ),
      onPressed: () => showLocalLibraryFilterSheet(context),
    );
  }
}

/// 本地库统一筛选面板：识别状态/来源/喜欢/歌词/字幕/评分/分级/销量/社团/CV/标签。
Future<void> showLocalLibraryFilterSheet(BuildContext context) async {
  final library = context.read<LibraryProvider>();
  await library.warmNetMetas();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      builder: (sheetContext, controller) => ListenableBuilder(
        listenable: library,
        builder: (sheetContext, _) {
          final scheme = Theme.of(sheetContext).colorScheme;
          final advanced = library.filterAdvanced;
          final circles = library.availableCircles;
          final vas = library.availableVas;
          final tags = library.availableTags;
          return ListView(
            controller: controller,
            padding: const EdgeInsets.all(UiSpacing.large),
            children: [
              Row(
                children: [
                  Text(
                    '筛选',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => library.clearFilters(),
                    child: const Text('清除'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('完成'),
                  ),
                ],
              ),
              _sectionTitle(sheetContext, '识别状态'),
              Wrap(
                spacing: UiSpacing.small,
                runSpacing: UiSpacing.xSmall,
                children: [
                  for (final (value, label) in const [
                    (LocalIdentifiedFilter.all, '全部'),
                    (LocalIdentifiedFilter.identified, '已识别'),
                    (LocalIdentifiedFilter.unident, '未识别'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: library.filterIdentified == value,
                      onSelected: (_) => library.setFilterIdentified(value),
                    ),
                ],
              ),
              const SizedBox(height: UiSpacing.medium),
              _sectionTitle(sheetContext, '来源文件夹'),
              Wrap(
                spacing: UiSpacing.small,
                runSpacing: UiSpacing.xSmall,
                children: [
                  ChoiceChip(
                    label: const Text('全部来源'),
                    selected: library.filterSourceFolder == null,
                    onSelected: (_) => library.setFilterSourceFolder(null),
                  ),
                  for (final folder in library.sourceFolders)
                    ChoiceChip(
                      label: Text(folder),
                      selected: library.filterSourceFolder == folder,
                      onSelected: (_) => library.setFilterSourceFolder(
                        library.filterSourceFolder == folder ? null : folder,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: UiSpacing.medium),
              _sectionTitle(sheetContext, '快捷筛选'),
              Wrap(
                spacing: UiSpacing.small,
                runSpacing: UiSpacing.xSmall,
                children: [
                  FilterChip(
                    label: const Text('仅喜欢'),
                    selected: library.filterLikedOnly,
                    onSelected: (v) => library.setFilterLikedOnly(v),
                  ),
                  FilterChip(
                    label: const Text('含歌词'),
                    selected: library.filterHasLyric,
                    onSelected: (v) => library.setFilterHasLyric(v),
                  ),
                  FilterChip(
                    label: const Text('含字幕'),
                    selected: library.filterHasSubtitle,
                    onSelected: (v) => library.setFilterHasSubtitle(v),
                  ),
                ],
              ),
              const SizedBox(height: UiSpacing.medium),
              _sectionTitle(sheetContext, '评分 ≥'),
              Wrap(
                spacing: UiSpacing.small,
                runSpacing: UiSpacing.xSmall,
                children: [
                  for (final rating in const [0.0, 1.0, 2.0, 3.0, 4.0, 4.5])
                    ChoiceChip(
                      label: Text(rating == 0 ? '不限' : '$rating'),
                      selected: advanced.minRating == rating,
                      onSelected: (_) => library.setFilterAdvanced(
                        SearchAdvanced(
                          minRating: rating,
                          age: advanced.age,
                          minSales: advanced.minSales,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: UiSpacing.small),
              SegmentedButton<AgeFilter>(
                segments: const [
                  ButtonSegment(value: AgeFilter.all, label: Text('全部')),
                  ButtonSegment(value: AgeFilter.sfw, label: Text('仅全年龄')),
                  ButtonSegment(value: AgeFilter.r18, label: Text('仅R18')),
                ],
                selected: {advanced.age},
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                onSelectionChanged: (selection) => library.setFilterAdvanced(
                  SearchAdvanced(
                    minRating: advanced.minRating,
                    age: selection.first,
                    minSales: advanced.minSales,
                  ),
                ),
              ),
              const SizedBox(height: UiSpacing.medium),
              _sectionTitle(sheetContext, '销量 ≥'),
              Wrap(
                spacing: UiSpacing.small,
                runSpacing: UiSpacing.xSmall,
                children: [
                  for (final sales in const [0, 100, 1000, 5000])
                    ChoiceChip(
                      label: Text(sales == 0 ? '不限' : '$sales+'),
                      selected: advanced.minSales == sales,
                      onSelected: (_) => library.setFilterAdvanced(
                        SearchAdvanced(
                          minRating: advanced.minRating,
                          age: advanced.age,
                          minSales: sales,
                        ),
                      ),
                    ),
                ],
              ),
              const Divider(height: UiSpacing.large),
              _sectionTitle(sheetContext, '社团（${circles.length}）'),
              if (library.filterCircle != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: UiSpacing.xSmall),
                  child: ActionChip(
                    label: Text('已选：${library.filterCircle}'),
                    onPressed: () => library.setFilterCircle(null),
                  ),
                ),
              SizedBox(
                height: 160,
                child: ListView(
                  children: [
                    for (final circle in circles)
                      ListTile(
                        dense: true,
                        title: Text(circle, maxLines: 1),
                        trailing: library.filterCircle == circle
                            ? Icon(Icons.check, color: scheme.primary)
                            : null,
                        onTap: () => library.setFilterCircle(
                          library.filterCircle == circle ? null : circle,
                        ),
                      ),
                  ],
                ),
              ),
              const Divider(),
              _sectionTitle(sheetContext, 'CV（${vas.length}）'),
              if (library.filterVas != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: UiSpacing.xSmall),
                  child: ActionChip(
                    label: Text('已选：${library.filterVas}'),
                    onPressed: () => library.setFilterVas(null),
                  ),
                ),
              SizedBox(
                height: 160,
                child: ListView(
                  children: [
                    for (final va in vas)
                      ListTile(
                        dense: true,
                        title: Text(va, maxLines: 1),
                        trailing: library.filterVas == va
                            ? Icon(Icons.check, color: scheme.primary)
                            : null,
                        onTap: () => library.setFilterVas(
                          library.filterVas == va ? null : va,
                        ),
                      ),
                  ],
                ),
              ),
              const Divider(),
              _sectionTitle(sheetContext, '标签（${tags.length}）'),
              if (tags.isEmpty)
                Text('暂无标签', style: TextStyle(color: scheme.onSurfaceVariant))
              else
                Wrap(
                  spacing: UiSpacing.small,
                  runSpacing: UiSpacing.xSmall,
                  children: [
                    for (final tag in tags)
                      FilterChip(
                        label: Text(tag),
                        selected: library.filterTags.contains(tag),
                        onSelected: (_) => library.toggleFilterTag(tag),
                      ),
                  ],
                ),
              const SizedBox(height: UiSpacing.large),
            ],
          );
        },
      ),
    ),
  );
}

Widget _sectionTitle(BuildContext context, String text) {
  return Padding(
    padding: const EdgeInsets.only(bottom: UiSpacing.xSmall),
    child: Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    ),
  );
}
