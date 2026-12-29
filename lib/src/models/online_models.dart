/// 在线模块数据模型（M12，Kikoeru API 响应映射）。
library;

import '../services/work_identity.dart';
import 'work_edition.dart';

/// 在线作品（/api/works 列表项 + /api/work/{id} 详情）。
class OnlineWork {
  const OnlineWork({
    required this.id,
    required this.title,
    this.titleTranslation,
    this.circleName,
    this.circleId,
    this.vas = const [],
    this.tags = const [],
    this.nsfw = false,
    this.release,
    this.dlCount,
    this.ratingCount,
    this.reviewCount,
    this.price,
    this.averageRating,
    this.sourceId,
    this.description,
    this.children,
    this.hasSubtitle = false,
    this.progress,
    this.myRating,
    this.reviewText,
    this.editions = const [],
    this.captionLanguage,
  });

  final int id;
  final bool hasSubtitle;
  final String title;
  final String? titleTranslation;
  final String? circleName;

  /// DLsite 源作品号（source_id，如 RJ01657200）——评论/详情跳转用。
  final String? sourceId;

  /// 服务端社团 id（相关推荐按社团检索用）。
  final int? circleId;
  final List<String> vas;
  final List<String> tags;
  final bool nsfw;
  final DateTime? release;
  final int? dlCount;

  /// 评价数（rate_count，snake_case 兼容）。
  final int? ratingCount;

  /// 评论数（review_count，snake_case 兼容）。
  final int? reviewCount;
  final int? price;
  final double? averageRating;
  final String? description;

  /// 文件树（详情接口返回；列表接口为 null）。
  final List<OnlineFileNode>? children;

  /// 当前登录用户的标记（marked/listening/listened/replay/postponed，2026-09-03）。
  final String? progress;

  /// 当前登录用户评分（1-5）。
  final int? myRating;

  /// 当前登录用户评语。
  final String? reviewText;
  final List<WorkEdition> editions;
  final String? captionLanguage;
  String? get siteCaptionLabel => onlineCaptionLabel(
    hasSubtitle: hasSubtitle,
    language: captionLanguage,
    title: title,
  );

  factory OnlineWork.fromJson(Map<String, dynamic> json) {
    return OnlineWork(
      id: int.parse('${json['id']}'),
      editions: workEditionsFromJson(json),
      captionLanguage: json['translation_info'] is Map
          ? json['translation_info']['lang']?.toString()
          : null,
      hasSubtitle:
          json['has_subtitle'] == true ||
          json['has_subtitle'] == 1 ||
          json['hasSubtitle'] == true,
      title: (json['title'] ?? '') as String,
      titleTranslation: json['titleTranslation'] as String?,
      circleName: (json['circle'] as Map<String, dynamic>?)?['name'] as String?,
      circleId: ((json['circle'] as Map<String, dynamic>?)?['id'] as num?)
          ?.toInt(),
      vas: ((json['vas'] as List?) ?? const [])
          .map((va) => ((va as Map)['name'] ?? '') as String)
          .where((name) => name.isNotEmpty)
          .toList(),
      tags: ((json['tags'] as List?) ?? const [])
          .map((tag) => ((tag as Map)['name'] ?? '') as String)
          .where((name) => name.isNotEmpty)
          .toList(),
      nsfw: json['nsfw'] == true || json['nsfw'] == 1,
      release: DateTime.tryParse((json['release'] ?? '') as String),
      // asmr.one 实际返回 snake_case；兼容旧镜像 camelCase。
      dlCount: (json['dl_count'] ?? json['dlCount']) as int?,
      ratingCount: ((json['rate_count'] ?? json['ratingCount']) as num?)
          ?.toInt(),
      reviewCount: ((json['review_count'] ?? json['reviewCount']) as num?)
          ?.toInt(),
      price: json['price'] as int?,
      averageRating:
          ((json['rate_average_2dp'] ?? json['averageRating']) as num?)
              ?.toDouble(),
      sourceId: json['source_id'] as String?,
      description: json['description'] as String?,
      children: (json['children'] as List?)
          ?.map(
            (child) => OnlineFileNode.fromJson(child as Map<String, dynamic>),
          )
          .toList(),
      progress: json['progress'] as String?,
      myRating: int.tryParse(
        '${json['userRating'] ?? json['my_rating'] ?? json['rating']}',
      ),
      reviewText: (json['review_text'] ?? json['reviewText']) as String?,
    );
  }

  /// RJ 号（服务端 id 即 DLsite 编号）。
  String get rjCode =>
      canonicalWorkKey(sourceId) ?? 'RJ${id.toString().padLeft(6, '0')}';
}

/// 在线文件树节点（type: folder / audio / video / text / image / other）。
class OnlineFileNode {
  const OnlineFileNode({
    required this.type,
    required this.title,
    this.hash,
    this.size,
    this.mediaStreamUrl,
    this.mediaDownloadUrl,
    this.children = const [],
  });

  final String type;
  final String title;

  /// 文件哈希（流媒体/下载 URL 的钥匙）。
  final String? hash;

  final int? size;
  final String? mediaStreamUrl;

  /// 服务端提供的完整下载 URL（raw 镜像域名）。
  final String? mediaDownloadUrl;
  final List<OnlineFileNode> children;

  bool get isFolder => type == 'folder';

  bool get isAudio => type == 'audio';

  factory OnlineFileNode.fromJson(Map<String, dynamic> json) {
    return OnlineFileNode(
      type: (json['type'] ?? 'file') as String,
      title: (json['title'] ?? json['name'] ?? '') as String,
      hash: json['hash'] as String?,
      size: int.tryParse('${json['size']}'),
      mediaStreamUrl: json['mediaStreamUrl'] as String?,
      mediaDownloadUrl: json['mediaDownloadUrl'] as String?,
      children: ((json['children'] as List?) ?? const [])
          .map(
            (child) => OnlineFileNode.fromJson(child as Map<String, dynamic>),
          )
          .toList(),
    );
  }
}

/// 已登录用户信息。
class OnlineUser {
  const OnlineUser({required this.id, required this.name});

  final int id;
  final String name;
}
