/// Tab2 搜索页（2026-09-03 迭代：统一条件对象模型）。
///
/// - 本地：条件 chips（类型+值+排除可切换），组合 AND/OR + 排除
///   后置硬过滤，完整命中本地库（含 NetMeta 回填字段）
/// - 全网：条件对象为源；单 include 条件转发给选择器/搜索组件
///   （多 include 的全网组合后续里程碑）
/// - 保留历史（条件序列化）、单字候选建议
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/net_meta.dart';
import '../models/search_advanced.dart';
import '../models/search_query.dart';
import '../models/work.dart';
import '../providers/library_provider.dart';
import '../providers/mirror_provider.dart';
import '../utils/ui_tokens.dart';
import '../widgets/enhanced_work_card.dart';
import '../widgets/library_visuals.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'online_search_section.dart';
import 'work_detail_screen.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.initialOnline = true});
  final bool initialOnline;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  /// 建议按作品源分开缓存，避免切到自建源后仍显示旧源的标签与声优。
  static final Map<(String, SearchConditionType), List<Map<String, dynamic>>>
  _cloudSuggestions = {};

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;

  late bool _onlineMode = widget.initialOnline;
  SearchCombine _combine = SearchCombine.and;
  final List<SearchCondition> _conditions = [];
  SearchAdvanced _advanced = const SearchAdvanced();
  bool _showAdvanced = false;
  bool _grid = true;
  final ScrollController _outerScroll = ScrollController();
  static const _gridKey = 'search_cover_grid';
  Future<void> _toggleGrid() async {
    setState(() => _grid = !_grid);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_gridKey, _grid);
  }

  int _editingIndex = -1;

  List<Work> _results = const [];
  bool _searched = false;

  List<String> _history = const [];
  static const _historyKey = 'search_history_v2';

  /// 递增使过期的 post-frame 滚动回调失效（清空条件/再次执行时）。
  int _scrollGeneration = 0;

  static const _typeLabels = <SearchConditionType, String>{
    SearchConditionType.keyword: '关键词',
    SearchConditionType.rj: 'RJ 号',
    SearchConditionType.tag: '标签',
    SearchConditionType.circle: '社团',
    SearchConditionType.va: '声优',
  };

  static const _typeIcons = <SearchConditionType, IconData>{
    SearchConditionType.keyword: Icons.text_fields,
    SearchConditionType.rj: Icons.tag,
    SearchConditionType.tag: Icons.label_outline,
    SearchConditionType.circle: Icons.group_outlined,
    SearchConditionType.va: Icons.mic_outlined,
  };

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _outerScroll.dispose();
    _controller.dispose();
    _focusNode.dispose();
    for (final node in _historyDeleteFocusNodes.values) {
      node.dispose();
    }
    _historyDeleteFocusNodes.clear();
    _emptyStateFocus.dispose();
    super.dispose();
  }

  // ---- 历史 ----

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _history = prefs.getStringList(_historyKey) ?? [];
        _grid = prefs.getBool(_gridKey) ?? true;
      });
    }
  }

  Future<void> _saveHistory() async {
    if (_conditions.isEmpty) return;
    final serialized = _serializeConditions();
    final prefs = await SharedPreferences.getInstance();
    final updated = [
      serialized,
      ..._history.where((h) => h != serialized),
    ].take(10).toList();
    if (mounted) setState(() => _history = updated);
    await prefs.setStringList(_historyKey, updated);
  }

  /// 删单条历史（左滑触发）。写盘与内存同步一起做完，
  /// 否则下次进页面这条"已删的"又回来了。
  Future<void> _removeHistory(String serialized) async {
    final updated = _history.where((h) => h != serialized).toList();
    if (mounted) setState(() => _history = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_historyKey, updated);
  }

  Future<void> _clearHistory() async {
    if (_history.isEmpty) return;
    if (mounted) setState(() => _history = const []);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_historyKey);
  }

  String _serializeConditions() {
    return _conditions
        .map(
          (c) =>
              '${c.type.name}:${c.exclude ? '!' : '+'}:${Uri.encodeComponent(c.value)}',
        )
        .join('|');
  }

  // ---- 条件操作 ----

  /// 是否为「CV 合作」检索：>=2 个非排除 va include 条件。
  bool get _isVaCollab {
    final vas = _conditions
        .where((c) => c.type == SearchConditionType.va && !c.exclude)
        .toList();
    return vas.length >= 2 && _combine == SearchCombine.and;
  }

  /// va 条件按合作分隔符拆分（×、x、顿号、逗号），自动多条件。
  static List<String> _splitVa(String raw) {
    return raw
        .split(RegExp(r'[×xX、，,；;]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  void _addCondition(SearchCondition c, {bool keyboard = false}) {
    setState(() => _conditions.add(c));
    _controller.clear();
    _run(keyboard: keyboard);
  }

  void _removeCondition(int index) {
    setState(() => _conditions.removeAt(index));
    _run();
  }

  void _toggleExclude(int index) {
    final c = _conditions[index];
    setState(() => _conditions[index] = c.copyWith(exclude: !c.exclude));
    _run();
  }

  void _editCondition(int index) {
    _editingIndex = index;
    _openAddSheet(initial: _conditions[index]);
  }

  // ---- 执行 ----

  /// 执行搜索并滚动到结果区。[keyboard] 表示由 TextField.onSubmitted
  /// 触发（软/硬件键盘路径）；按钮、chips 等指针触发保持动画。
  ///
  /// [_scrollGeneration] 使清空条件 / 重复执行后，先前排队的滚动回调作废，
  /// 只按最新一次搜索的实际 UI 滚动定位，不参与查询语义。
  Future<void> _run({bool keyboard = false}) async {
    _focusNode.unfocus();
    final generation = ++_scrollGeneration;
    if (_outerScroll.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_outerScroll.hasClients ||
            generation != _scrollGeneration) {
          return;
        }
        if (keyboard || MediaQuery.disableAnimationsOf(context)) {
          _outerScroll.jumpTo(_outerScroll.position.maxScrollExtent);
        } else {
          _outerScroll.animateTo(
            _outerScroll.position.maxScrollExtent,
            duration: UiMotion.primary,
            curve: UiMotion.entryCurve,
          );
        }
      });
    }
    if (_onlineMode) {
      // 全网：交给 OnlineSearchSection（用第一个 include 条件检索）。
      setState(() {});
      return;
    }
    final library = context.read<LibraryProvider>();
    final db = library.database;
    final query = SearchQuery(conditions: _conditions, combine: _combine);
    final result = <Work>[];
    if (query.isEmpty) {
      setState(() {
        _results = const [];
        _searched = false;
      });
      return;
    }
    for (final work in library.works) {
      NetMeta? meta;
      if (db != null && work.rjCode != null) {
        meta = library.netMetaOf(work) ?? await db.queryNetMeta(work.rjCode!);
      }
      if (query.matches(work, meta: meta) &&
          applyLocalAdvanced(work, meta, _advanced)) {
        result.add(work);
      }
    }
    if (!mounted) return;
    setState(() {
      _results = result;
      _searched = true;
    });
    _saveHistory();
  }

  /// 输入框提交：有文字先加 keyword 条件，再执行搜索。
  /// [keyboard] 仅由 TextField.onSubmitted（键盘回车）传入。
  void _startSearchFromInput({bool keyboard = false}) {
    final text = _controller.text.trim();
    if (text.isNotEmpty) {
      _addCondition(
        SearchCondition(type: SearchConditionType.keyword, value: text),
        keyboard: keyboard,
      );
      return; // _addCondition 内部已 _run
    }
    if (_onlineMode || _conditions.isNotEmpty) {
      _run(keyboard: keyboard);
    }
  }

  void _clearConditions() {
    // 作废仍在排队的"滚动到结果区"回调，避免清空后又被拖到底部。
    _scrollGeneration++;
    setState(() {
      _conditions.clear();
      _results = const [];
      _searched = false;
      _controller.clear();
    });
  }

  // ---- 添加条件弹层 ----

  Future<void> _openAddSheet({SearchCondition? initial}) async {
    final library = context.read<LibraryProvider>();
    await library.warmNetMetas();
    final mirror = context.read<MirrorProvider>();
    final sourceHost = mirror.worksHost;
    if (!mounted) return;
    var type = initial?.type ?? SearchConditionType.keyword;
    final controller = TextEditingController(
      text: initial != null ? initial.displayValue : '',
    );
    // 编辑态同样把既有值显示在输入框：RawAutocomplete 用外部 controller/focus。
    final sheetFocus = FocusNode();
    var exclude = initial?.exclude ?? false;
    var cloudLoading = false;

    // 懒加载全站建议（tag/circle/va 首次拉取缓存）。
    Future<void> ensureCloud() async {
      if (type != SearchConditionType.tag &&
          type != SearchConditionType.circle &&
          type != SearchConditionType.va) {
        return;
      }
      if (_cloudSuggestions.containsKey((sourceHost, type))) return;
      cloudLoading = true;
      try {
        final list = switch (type) {
          SearchConditionType.tag => await mirror.api.getAllTags(),
          SearchConditionType.circle => await mirror.api.getAllCircles(),
          _ => await mirror.api.getAllVas(),
        };
        if (mirror.worksHost != sourceHost) return;
        if (_cloudSuggestions.length >= 24) {
          _cloudSuggestions.remove(_cloudSuggestions.keys.first);
        }
        _cloudSuggestions[(sourceHost, type)] = list;
      } catch (_) {
        // 全站不可用 → 仅本地候选。
      } finally {
        cloudLoading = false;
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return StatefulBuilder(
          builder: (sheetContext, setSheet) {
            // 类型切换时懒拉全站建议。
            Future<void> onType(SearchConditionType t) async {
              setSheet(() => type = t);
              await ensureCloud();
              if (sheetContext.mounted) setSheet(() {});
            }

            // 键盘避让只跟随 viewInsets（系统自身有动画），不叠加第二段延迟。
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
              ),
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    UiSpacing.large,
                    UiSpacing.small,
                    UiSpacing.large,
                    UiSpacing.large,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            initial == null ? '添加条件' : '编辑条件',
                            style: Theme.of(sheetContext).textTheme.titleMedium,
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      if (!_onlineMode)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            '添加后将按「${_combine == SearchCombine.and ? '全部满足 AND' : '任一满足 OR'}」组合'
                            '${_combine == SearchCombine.and ? '（可在搜索页切换）' : '（可在搜索页切换）'}',
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      // 类型 chips（Wrap 防大字体溢出）。
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final t in SearchConditionType.values)
                            ChoiceChip(
                              label: Text(
                                _typeLabels[t]!,
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: type == t,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => onType(t),
                            ),
                        ],
                      ),
                      const SizedBox(height: UiSpacing.medium),
                      // 值输入框（kikoflu 式 RawAutocomplete：输入实时下拉补全）。
                      RawAutocomplete<Map<String, dynamic>>(
                        textEditingController: controller,
                        focusNode: sheetFocus,
                        optionsBuilder: (val) {
                          if (type == SearchConditionType.rj) {
                            return const Iterable<Map<String, dynamic>>.empty();
                          }
                          final q = val.text.trim().toLowerCase();
                          return _autocompleteOptions(type, q);
                        },
                        displayStringForOption: (o) => o['name'] as String,
                        onSelected: (o) {
                          // 同步外层 controller（底部「添加」按钮读取它）。
                          controller.text = o['name'] as String? ?? '';
                          setSheet(() {});
                        },
                        optionsViewBuilder: (context, onSelected, options) {
                          return Align(
                            alignment: Alignment.topLeft,
                            child: Material(
                              elevation: 4,
                              borderRadius: BorderRadius.circular(
                                UiRadii.control,
                              ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 220,
                                  maxWidth: 320,
                                ),
                                child: ListView.builder(
                                  padding: EdgeInsets.zero,
                                  shrinkWrap: true,
                                  itemCount: options.length,
                                  itemBuilder: (context, index) {
                                    final o = options.elementAt(index);
                                    return ListTile(
                                      dense: true,
                                      visualDensity: VisualDensity.compact,
                                      leading: (o['local'] == true)
                                          ? Icon(
                                              Icons.folder_outlined,
                                              size: 16,
                                              color: scheme.primary,
                                            )
                                          : Icon(
                                              Icons.cloud_outlined,
                                              size: 16,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      title: Text(
                                        o['name'] as String,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      trailing: o['count'] != null
                                          ? Text(
                                              '${o['count']}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: scheme.onSurfaceVariant,
                                              ),
                                            )
                                          : null,
                                      onTap: () => onSelected(o),
                                    );
                                  },
                                ),
                              ),
                            ),
                          );
                        },
                        fieldViewBuilder:
                            (
                              context,
                              textController,
                              focusNode,
                              onFieldSubmitted,
                            ) {
                              return TextField(
                                controller: textController,
                                focusNode: focusNode,
                                autofocus: true,
                                onChanged: (_) {
                                  controller.text = textController.text;
                                },
                                decoration: InputDecoration(
                                  hintText: type == SearchConditionType.rj
                                      ? '输入数字自动补 RJ（如 416816）'
                                      : '输入${_typeLabels[type]}，实时弹推荐',
                                  isDense: true,
                                  border: const OutlineInputBorder(),
                                  suffixIcon: type != SearchConditionType.rj
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.arrow_drop_down,
                                          ),
                                          onPressed: () =>
                                              textController.selection =
                                                  TextSelection.collapsed(
                                                    offset: textController
                                                        .text
                                                        .length,
                                                  ),
                                        )
                                      : null,
                                ),
                                onSubmitted: (text) {
                                  controller.text = textController.text;
                                  var raw = controller.text.trim();
                                  if (raw.isEmpty) return;
                                  if (type == SearchConditionType.rj &&
                                      RegExp(r'^\d{4,}$').hasMatch(raw)) {
                                    raw = 'RJ$raw';
                                  }
                                  final cond = SearchCondition(
                                    type: type,
                                    value: raw,
                                    exclude: exclude,
                                  );
                                  _commitCondition(sheetContext, cond);
                                },
                              );
                            },
                      ),
                      if (cloudLoading)
                        const Padding(
                          padding: EdgeInsets.all(4),
                          child: Center(
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                      const SizedBox(height: UiSpacing.small),
                      // 排除 + 添加。
                      Row(
                        children: [
                          const Text('排除', style: TextStyle(fontSize: 14)),
                          Switch(
                            value: exclude,
                            onChanged: (v) => setSheet(() => exclude = v),
                          ),
                          const Spacer(),
                          FilledButton(
                            onPressed: () {
                              var raw = controller.text.trim();
                              if (raw.isEmpty) {
                                Navigator.of(sheetContext).pop();
                                return;
                              }
                              if (type == SearchConditionType.rj &&
                                  RegExp(r'^\d{4,}$').hasMatch(raw)) {
                                raw = 'RJ$raw';
                              }
                              final cond = SearchCondition(
                                type: type,
                                value: raw,
                                exclude: exclude,
                              );
                              if (_editingIndex >= 0) {
                                setState(
                                  () => _conditions[_editingIndex] = cond,
                                );
                                _editingIndex = -1;
                              } else {
                                // CV 合作：va 输入可一次性多位（×/顿号/逗号）。
                                if (type == SearchConditionType.va &&
                                    !exclude) {
                                  final parts = _splitVa(raw);
                                  for (final part in parts) {
                                    _conditions.add(
                                      SearchCondition(
                                        type: type,
                                        value: part,
                                        exclude: exclude,
                                      ),
                                    );
                                  }
                                  if (parts.length >= 2 &&
                                      _combine == SearchCombine.or) {
                                    _combine = SearchCombine.and;
                                    WidgetsBinding.instance.addPostFrameCallback((
                                      _,
                                    ) {
                                      if (sheetContext.mounted) {
                                        ScaffoldMessenger.of(
                                          sheetContext,
                                        ).showSnackBar(
                                          const SnackBar(
                                            content: Text(
                                              '多位声优已按合作（全部满足 AND）添加；单人名去掉 ✓ 可回到 OR',
                                            ),
                                            duration: Duration(seconds: 4),
                                          ),
                                        );
                                      }
                                    });
                                  }
                                } else {
                                  _conditions.add(cond);
                                }
                              }
                              Navigator.of(sheetContext).pop();
                              _run();
                            },
                            child: Text(initial == null ? '添加' : '保存'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(sheetFocus.dispose);
    _editingIndex = -1;
  }

  // ---- 条件添加辅助（RawAutocomplete options / commit）----

  List<Map<String, dynamic>> _autocompleteOptions(
    SearchConditionType type,
    String q,
  ) {
    final library = context.read<LibraryProvider>();
    final local = <String>{};
    for (final w in library.works) {
      final meta = library.netMetaOf(w);
      switch (type) {
        case SearchConditionType.tag:
          local.addAll(w.tags);
          local.addAll(meta?.netTags ?? const []);
        case SearchConditionType.circle:
          if (w.circleName != null) local.add(w.circleName!);
          if (meta?.netCircle != null) local.add(meta!.netCircle!);
        case SearchConditionType.va:
          local.addAll(w.vasNames);
          local.addAll(meta?.netVas ?? const []);
        default:
          if (w.rjCode != null) local.add(w.rjCode!);
          local.add(w.title);
          if (w.circleName != null) local.add(w.circleName!);
          if (meta?.netCircle != null) local.add(meta!.netCircle!);
          local.addAll(w.vasNames);
          local.addAll(meta?.netVas ?? const []);
      }
    }
    final out = <Map<String, dynamic>>[];
    final localList = local.where((e) => e.isNotEmpty).toList()..sort();
    for (final e in localList) {
      if (q.isEmpty || e.toLowerCase().contains(q)) {
        out.add({'name': e, 'count': null, 'local': true});
      }
    }
    final cloud =
        _cloudSuggestions[(context.read<MirrorProvider>().worksHost, type)];
    if (cloud != null) {
      final seen = localList.toSet();
      for (final item in cloud) {
        final name = (item['name'] as String?) ?? '';
        if (name.isEmpty || seen.contains(name)) continue;
        if (q.isEmpty || name.toLowerCase().contains(q)) {
          out.add({'name': name, 'count': item['count'] ?? 0, 'local': false});
        }
      }
    }
    return out.take(50).toList();
  }

  void _commitCondition(BuildContext sheetContext, SearchCondition cond) {
    if (_editingIndex >= 0) {
      setState(() => _conditions[_editingIndex] = cond);
      _editingIndex = -1;
    } else {
      setState(() => _conditions.add(cond));
    }
    Navigator.of(sheetContext).pop();
    _run();
  }

  // ---- 历史还原 ----

  /// 空态标题焦点（不可编辑终点，替代唤起键盘的搜索框）。
  final FocusNode _emptyStateFocus = FocusNode(
    debugLabel: 'search-empty-state',
  );

  /// 历史行删除按钮焦点（按序列化串稳定复用，行删除后移交给邻行）。
  final Map<String, FocusNode> _historyDeleteFocusNodes = {};
  FocusNode _historyDeleteFocus(String h) =>
      _historyDeleteFocusNodes.putIfAbsent(h, FocusNode.new);

  /// 010：删除历史并把焦点交给下一条（无则上一条，整份清空则由空态接管）。
  void _removeHistoryWithFocus(String h) {
    final index = _history.indexOf(h);
    if (index < 0) return; // 已删（滑动/按钮并发）不重复写。
    String? next;
    if (index + 1 < _history.length) {
      next = _history[index + 1];
    } else if (index - 1 >= 0) {
      next = _history[index - 1];
    }
    unawaited(_removeHistory(h));
    // 目标行节点现在就取引用：下一帧若目标行也被删，过期回调不得
    // 再为已移除的行凭空创建节点。
    final FocusNode? targetNode = next == null
        ? null
        : _historyDeleteFocusNodes[next];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 行已离树后再释放其焦点节点（下一帧，防 detach 前使用）。
      _historyDeleteFocusNodes.remove(h)?.dispose();
      if (targetNode != null) {
        targetNode.requestFocus();
      } else {
        // 历史清空 → 焦点到空态标题（不可编辑，指针不会唤起键盘）。
        _emptyStateFocus.requestFocus();
      }
    });
  }

  /// 010：历史序列化串 → 条件列表（存储/还原/UI 展示共用同一解析，
  /// schema 不变：type:exclude:UriEncode）。
  List<SearchCondition> _decodeHistory(String serialized) {
    final conditions = <SearchCondition>[];
    for (final p in serialized.split('|')) {
      final seg = p.split(':');
      if (seg.length != 3) continue;
      final type = SearchConditionType.values
          .where((t) => t.name == seg[0])
          .firstOrNull;
      if (type == null) continue;
      // 旧数据可能带非法百分号转义：跳过坏段而不是让构建抛异常。
      final String value;
      try {
        value = Uri.decodeComponent(seg[2]);
      } on FormatException {
        continue;
      }
      conditions.add(
        SearchCondition(type: type, exclude: seg[1] == '!', value: value),
      );
    }
    return conditions;
  }

  /// 010：历史行的人类可读名称（不再显示编码串）。
  String _historyDisplay(String serialized) => _decodeHistory(
    serialized,
  ).map((c) => c.exclude ? '排除 ${c.displayValue}' : c.displayValue).join('、');

  void _restoreHistory(String serialized) {
    _clearConditions();
    _conditions.addAll(_decodeHistory(serialized));
    setState(() {});
    _run();
  }

  // ---- UI ----

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索'),
        actions: [
          IconButton(
            tooltip: _grid ? '切换为列表' : '切换为双栏封面',
            onPressed: _toggleGrid,
            icon: Icon(
              _grid ? Icons.view_list_outlined : Icons.grid_view_rounded,
            ),
          ),
          IconButton(
            tooltip: '展开搜索条件',
            onPressed: () {
              if (_outerScroll.hasClients) {
                if (MediaQuery.disableAnimationsOf(context)) {
                  _outerScroll.jumpTo(0);
                } else {
                  _outerScroll.animateTo(
                    0,
                    duration: UiMotion.primary,
                    curve: UiMotion.entryCurve,
                  );
                }
              }
            },
            icon: const Icon(Icons.tune),
          ),
          if (_conditions.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: '清空条件',
              onPressed: _clearConditions,
            ),
        ],
      ),
      body: NestedScrollView(
        controller: _outerScroll,
        headerSliverBuilder: (context, innerScrolled) => [
          SliverToBoxAdapter(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: true, label: Text('全网')),
                            ButtonSegment(value: false, label: Text('本地')),
                          ],
                          selected: {_onlineMode},
                          onSelectionChanged: (v) {
                            setState(() => _onlineMode = v.first);
                            _run();
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      PopupMenuButton<SearchCombine>(
                        tooltip: '组合条件',
                        initialValue: _combine,
                        onSelected: (v) {
                          setState(() => _combine = v);
                          _run();
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: SearchCombine.and,
                            child: Text('全部满足 AND'),
                          ),
                          PopupMenuItem(
                            value: SearchCombine.or,
                            child: Text('任一满足 OR'),
                          ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Row(
                            children: [
                              Text(
                                _combine == SearchCombine.and ? '全部' : '任一',
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                              const Icon(Icons.expand_more, size: 18),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // 添加条件
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UiSpacing.medium,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          decoration: InputDecoration(
                            hintText: _conditions.isEmpty
                                ? '作品、作者或作品号'
                                : '继续添加关键词',
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 20,
                            ),
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide.none,
                            ),
                          ),
                          // 键盘提交路径：显式区分于指针触发的搜索按钮。
                          onSubmitted: (text) =>
                              _startSearchFromInput(keyboard: true),
                        ),
                      ),
                      const SizedBox(width: UiSpacing.xSmall),
                      // 明确「搜索」按钮：提交输入并执行。
                      IconButton.filled(
                        onPressed: _startSearchFromInput,
                        tooltip: '搜索',
                        icon: const Icon(Icons.search),
                      ),
                      const SizedBox(width: UiSpacing.xSmall),
                      IconButton.filledTonal(
                        onPressed: () => _openAddSheet(),
                        icon: const Icon(Icons.add),
                        tooltip: '添加条件（支持排除与组合）',
                      ),
                    ],
                  ),
                ),
                // 条件 chips 区
                if (_conditions.isNotEmpty) ...[
                  if (_isVaCollab)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        UiSpacing.medium,
                        UiSpacing.xSmall,
                        UiSpacing.medium,
                        0,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.groups_2_outlined,
                            size: 15,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'CV 合作检索：作品需同时含这些声优（全部满足 AND）',
                              style: TextStyle(
                                fontSize: 11,
                                color: scheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: UiSpacing.medium,
                      vertical: UiSpacing.xSmall,
                    ),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (var i = 0; i < _conditions.length; i++) ...[
                          if (i > 0)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                              ),
                              child: Text(
                                _combine == SearchCombine.and ? '且' : '或',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          // 010：明确「编辑条件」动作——可见编辑图标 +
                          // 具名语义（点击编辑、长按快捷切换排除保留）；
                          // InputChip 去掉空 onPressed（无嵌套惰性吞点击），
                          // 类型/排除文字 + 图标双重标识与删除 X 原样保留。
                          Semantics(
                            button: true,
                            label:
                                '编辑条件：${_conditions[i].exclude ? '排除 ' : ''}${_conditions[i].displayValue}',
                            child: GestureDetector(
                              // 010：长按快捷切换排除（真实命中测试的手势路径）。
                              onLongPress: () => _toggleExclude(i),
                              child: InputChip(
                                avatar: Icon(
                                  _conditions[i].exclude
                                      ? Icons.block
                                      : _typeIcons[_conditions[i].type],
                                  size: 15,
                                  color: _conditions[i].exclude
                                      ? scheme.error
                                      : scheme.primary,
                                ),
                                label: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        _conditions[i].exclude
                                            ? '排除 ${_conditions[i].displayValue}'
                                            : _conditions[i].displayValue,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                    const SizedBox(width: UiSpacing.xSmall),
                                    Icon(
                                      Icons.edit_outlined,
                                      size: 13,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ],
                                ),
                                visualDensity: VisualDensity.compact,
                                // 010：真实点击/键盘激活 = 编辑条件。
                                onPressed: () => _editCondition(i),
                                onDeleted: () => _removeCondition(i),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                // 高级筛选（搜索 M3：评分/年龄/销量）。
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: UiSpacing.medium,
                  ),
                  child: Row(
                    children: [
                      TextButton.icon(
                        onPressed: () =>
                            setState(() => _showAdvanced = !_showAdvanced),
                        icon: Icon(
                          Icons.tune,
                          size: 16,
                          color: _advanced.isActive
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        label: Text(
                          _advanced.isActive ? '筛选已启用' : '筛选',
                          style: TextStyle(
                            fontSize: 13,
                            color: _advanced.isActive
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_showAdvanced)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      UiSpacing.medium,
                      0,
                      UiSpacing.medium,
                      UiSpacing.xSmall,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text('评分≥', style: TextStyle(fontSize: 12)),
                        for (final r in const <double>[0, 1, 2, 3, 4, 4.5])
                          ChoiceChip(
                            label: Text(
                              r == 0 ? '不限' : '$r',
                              style: const TextStyle(fontSize: 11),
                            ),
                            selected:
                                (_advanced.minRating == r && r != 0) ||
                                (r == 0 && _advanced.minRating == 0),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setState(() {
                                _advanced = SearchAdvanced(
                                  minRating: r,
                                  age: _advanced.age,
                                  minSales: _advanced.minSales,
                                );
                              });
                              _run();
                            },
                          ),
                        const SizedBox(width: 4),
                        SegmentedButton<AgeFilter>(
                          segments: const [
                            ButtonSegment(
                              value: AgeFilter.all,
                              label: Text('全年龄'),
                            ),
                            ButtonSegment(
                              value: AgeFilter.sfw,
                              label: Text('仅全年龄'),
                            ),
                            ButtonSegment(
                              value: AgeFilter.r18,
                              label: Text('仅R18'),
                            ),
                          ],
                          selected: {_advanced.age},
                          style: const ButtonStyle(
                            visualDensity: VisualDensity.compact,
                          ),
                          onSelectionChanged: (v) {
                            setState(() {
                              _advanced = SearchAdvanced(
                                minRating: _advanced.minRating,
                                age: v.first,
                                minSales: _advanced.minSales,
                              );
                            });
                            _run();
                          },
                        ),
                      ],
                    ),
                  ),
                // 顶栏联动（T-D04）只包结果区：本页 body 顶部还有搜索框与条件
                // chips 是固定的，遮罩包整列会盖在它们上面（hairline 出现在
                // 不滚动的位置，看着像渲染 bug）。
              ],
            ),
          ),
        ],
        body: _buildBody(context, scheme),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ColorScheme scheme) {
    if (_onlineMode) {
      final inc = _conditions.where((c) => !c.exclude).toList();
      final exc = _conditions.where((c) => c.exclude).toList();
      // 统一走组合检索：>=1 include 均可用（单条件也可收窄 + 高级筛选）。
      if (inc.isNotEmpty) {
        return OnlineCombineSearch(
          key: ValueKey(
            '${_serializeConditions()}|$_combine|${_advanced.minRating}|${_advanced.age}|${_advanced.minSales}|${context.watch<MirrorProvider>().worksHost}',
          ),
          grid: _grid,
          includes: inc,
          excludes: exc,
          combine: _combine,
          advanced: _advanced,
        );
      }
      // 全网无 include 条件：提示先添加条件。
      return const LibraryEmptyState(
        icon: Icons.search_rounded,
        title: '找到你想听的声音',
        message: '搜索作品、社团或声优，\n也可以添加条件，组合筛选你的下一次聆听。',
      );
    }

    if (_results.isNotEmpty) {
      Widget item(BuildContext context, int index) => EnhancedWorkCard(
        work: _results[index],
        size: _grid ? WorkCardSize.medium : WorkCardSize.list,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => WorkDetailScreen(work: _results[index]),
          ),
        ),
      );
      return _grid
          ? MasonryGridView.count(
              key: const PageStorageKey('local_search_grid'),
              padding: const EdgeInsets.all(16),
              crossAxisCount: 2,
              mainAxisSpacing: 16,
              crossAxisSpacing: 12,
              itemCount: _results.length,
              itemBuilder: item,
            )
          : ListView.builder(
              key: const PageStorageKey('local_search_list'),
              itemCount: _results.length,
              itemBuilder: item,
            );
    }
    if (_searched) {
      return Center(
        child: Text(
          '没有满足条件的作品',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    // 空态：历史 + 引导。
    if (_history.isNotEmpty) {
      return ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              UiSpacing.medium,
              UiSpacing.medium,
              UiSpacing.small,
              0,
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '最近搜索',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ),
                TextButton(onPressed: _clearHistory, child: const Text('清空')),
              ],
            ),
          ),
          for (final h in _history)
            // 左滑删单条（T-E10）+ 行末 48dp 删除按钮（010）：两条路径
            // 共用 _removeHistory(h)，一次只删一条、不触发还原。
            Dismissible(
              key: ValueKey('search_history_$h'),
              direction: DismissDirection.endToStart,
              // 左滑与按钮走同一删除路径（含焦点交接）。
              onDismissed: (_) {
                _removeHistoryWithFocus(h);
              },
              background: Container(
                alignment: Alignment.centerRight,
                color: Theme.of(context).colorScheme.errorContainer,
                padding: const EdgeInsets.only(right: UiSpacing.large),
                child: Icon(
                  Icons.delete_outline,
                  color: Theme.of(context).colorScheme.onErrorContainer,
                ),
              ),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.history, size: 18),
                title: Text(
                  _historyDisplay(h),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => _restoreHistory(h),
                trailing: Semantics(
                  button: true,
                  label: '删除历史：${_historyDisplay(h)}',
                  child: IconButton(
                    tooltip: '删除',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    focusNode: _historyDeleteFocus(h),
                    onPressed: () => _removeHistoryWithFocus(h),
                    icon: const Icon(Icons.delete_outline, size: 20),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Center(
      child: Focus(
        focusNode: _emptyStateFocus,
        child: Padding(
          padding: const EdgeInsets.all(UiSpacing.large),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.manage_search,
                size: 56,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: UiSpacing.medium),
              Text(
                '输入关键词，或用「+」组合多个条件',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: UiSpacing.xSmall),
              Text(
                '支持：全部满足(AND) / 任一满足(OR) / 排除；点击条件可编辑',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
