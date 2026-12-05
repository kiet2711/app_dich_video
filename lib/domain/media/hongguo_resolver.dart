import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../data/repository/settings_repository.dart';
import 'network_header_helper.dart';
import 'hongguo_cenc_decryptor.dart';
import 'hongguo/hongguo_local_engine.dart';
import 'video_cache_manager.dart';

class HongguoDramaItem {
  final String seriesId;
  final String title;
  final String cover;
  final int episodeCount;
  final List<String> tags;
  final String intro;
  final List<String> vidList;
  final String metricText;
  final int? rank;
  final List<String> statusTags;
  final String sourceCategory;
  final List<String> categoryIds;

  const HongguoDramaItem({
    required this.seriesId,
    required this.title,
    required this.cover,
    required this.episodeCount,
    this.tags = const [],
    this.intro = '',
    this.vidList = const [],
    this.metricText = '',
    this.rank,
    this.statusTags = const [],
    this.sourceCategory = '',
    this.categoryIds = const [],
  });

  HongguoDramaItem copyWith({
    String? seriesId,
    String? title,
    String? cover,
    int? episodeCount,
    List<String>? tags,
    String? intro,
    List<String>? vidList,
    String? metricText,
    int? rank,
    List<String>? statusTags,
    String? sourceCategory,
    List<String>? categoryIds,
  }) {
    return HongguoDramaItem(
      seriesId: seriesId ?? this.seriesId,
      title: title ?? this.title,
      cover: cover ?? this.cover,
      episodeCount: episodeCount ?? this.episodeCount,
      tags: tags ?? this.tags,
      intro: intro ?? this.intro,
      vidList: vidList ?? this.vidList,
      metricText: metricText ?? this.metricText,
      rank: rank ?? this.rank,
      statusTags: statusTags ?? this.statusTags,
      sourceCategory: sourceCategory ?? this.sourceCategory,
      categoryIds: categoryIds ?? this.categoryIds,
    );
  }
}

class HongguoEpisodeItem {
  final int index; // Tập 1, 2, 3...
  final String vid;
  final String title;
  final bool isAccessible;

  const HongguoEpisodeItem({
    required this.index,
    required this.vid,
    required this.title,
    this.isAccessible = true,
  });
}

class HongguoDramaDetail {
  final String seriesId;
  final String title;
  final String cover;
  final String intro;
  final int totalEpisodes;
  final List<String> tags;
  final List<HongguoEpisodeItem> episodes;
  final int accessibleEpisodes;
  final String sourceCategory;
  final List<String> categoryIds;

  const HongguoDramaDetail({
    required this.seriesId,
    required this.title,
    required this.cover,
    required this.intro,
    required this.totalEpisodes,
    this.tags = const [],
    this.episodes = const [],
    this.accessibleEpisodes = 3,
    this.sourceCategory = '',
    this.categoryIds = const [],
  });

  HongguoDramaDetail copyWith({
    String? seriesId,
    String? title,
    String? cover,
    String? intro,
    int? totalEpisodes,
    List<String>? tags,
    List<HongguoEpisodeItem>? episodes,
    int? accessibleEpisodes,
    String? sourceCategory,
    List<String>? categoryIds,
  }) {
    return HongguoDramaDetail(
      seriesId: seriesId ?? this.seriesId,
      title: title ?? this.title,
      cover: cover ?? this.cover,
      intro: intro ?? this.intro,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      tags: tags ?? this.tags,
      episodes: episodes ?? this.episodes,
      accessibleEpisodes: accessibleEpisodes ?? this.accessibleEpisodes,
      sourceCategory: sourceCategory ?? this.sourceCategory,
      categoryIds: categoryIds ?? this.categoryIds,
    );
  }
}

class HongguoBrowseResult {
  final List<HongguoDramaItem> items;
  final int currentPage;
  final int totalPages;
  final int totalItems;

  const HongguoBrowseResult({
    required this.items,
    this.currentPage = 1,
    this.totalPages = 1,
    this.totalItems = 0,
  });
}

class HongguoCategory {
  final String slug;
  final String label;

  const HongguoCategory({required this.slug, required this.label});
}

class HongguoGenre {
  final String slug;
  final String label;

  const HongguoGenre({required this.slug, required this.label});
}

class HongguoResolver {
  static const String siteOrigin = 'https://hongguoduanju.com';
  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  final Dio dio;
  final bool _hasCustomDio;

  HongguoResolver({Dio? dio})
    : _hasCustomDio = dio != null,
      dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              followRedirects: true,
              headers: {
                'User-Agent': defaultUserAgent,
                'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
                'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
                'Referer': '$siteOrigin/',
              },
            ),
          );

  static const List<HongguoCategory> categories = [
    HongguoCategory(slug: 'discover', label: '✨ Đề Xuất'),
    HongguoCategory(slug: 'rank/hot-drama', label: '🔥 BXH'),
    HongguoCategory(slug: 'category/real-drama', label: '🎬 Người Thật'),
    HongguoCategory(slug: 'category/comic-drama', label: '🎨 Hoạt Hình'),
    HongguoCategory(slug: 'category/ai-drama', label: '🤖 Phim AI'),
  ];

  /// Toàn bộ 10 Bảng Xếp Hạng thực tế trên hongguoduanju.com
  static const List<HongguoCategory> rankBoards = [
    HongguoCategory(slug: 'rank/hot-drama', label: '🔥 Hot Tổng Hợp'),
    HongguoCategory(slug: 'rank/hot-real-drama', label: '🎬 Hot Người Thật'),
    HongguoCategory(slug: 'rank/hot-comic-drama', label: '🎨 Hot Hoạt Hình'),
    HongguoCategory(slug: 'rank/hot-ai-drama', label: '🤖 Hot Phim AI'),
    HongguoCategory(slug: 'rank/hot-search-drama', label: '🔍 Hot Tìm Kiếm'),
    HongguoCategory(slug: 'rank/must-watch-drama', label: '⭐ Phải Xem'),
    HongguoCategory(slug: 'rank/new-drama', label: '🆕 Phim Mới'),
    HongguoCategory(slug: 'rank/prestige-drama', label: '🏅 Điểm Cao / Uy Tín'),
    HongguoCategory(slug: 'rank/followed-drama', label: '❤️ Sưu Tầm Nhiều'),
    HongguoCategory(slug: 'rank/subscribe-drama', label: '📅 Hóng / Đặt Lịch'),
  ];

  static const List<HongguoGenre> realDramaGenres = [
    HongguoGenre(slug: '', label: 'Tất cả'),
    HongguoGenre(slug: 'fantasy', label: 'Tu tiên / Huyền huyễn (玄幻)'),
    HongguoGenre(slug: 'youth', label: 'Học đường / Thanh xuân (青春)'),
    HongguoGenre(slug: 'romance', label: 'Tình cảm (爱情)'),
    HongguoGenre(slug: 'clan', label: 'Hào môn / Gia tộc (家族)'),
    HongguoGenre(slug: 'comeback', label: 'Nghịch tập (逆袭)'),
    HongguoGenre(slug: 'urban', label: 'Đô thị (都市)'),
    HongguoGenre(slug: 'costume', label: 'Cổ trang (古装)'),
    HongguoGenre(slug: 'sci-fi', label: 'Khoa huyễn (科幻)'),
    HongguoGenre(slug: 'wonder', label: 'Kỳ ảo (奇幻)'),
    HongguoGenre(slug: 'drama', label: 'Chính kịch / Tâm lý (剧情)'),
    HongguoGenre(slug: 'action-adventure', label: 'Hành động / Phiêu lưu (动作冒险)'),
    HongguoGenre(slug: 'supernatural', label: 'Linh dị / Chí quái (志怪)'),
    HongguoGenre(slug: 'cute-kids', label: 'Manh bảo (萌宝)'),
    HongguoGenre(slug: 'growth', label: 'Trưởng thành (成长)'),
    HongguoGenre(slug: 'family', label: 'Gia đình (家庭)'),
    HongguoGenre(slug: 'period', label: 'Niên đại (年代)'),
    HongguoGenre(slug: 'suspense', label: 'Hồi hộp / Trinh thám (悬疑)'),
    HongguoGenre(slug: 'thriller', label: 'Giật gân (惊悚)'),
    HongguoGenre(slug: 'horror', label: 'Kinh dị (恐怖)'),
    HongguoGenre(slug: 'legend', label: 'Kỳ truyện / Giang hồ (传奇)'),
    HongguoGenre(slug: 'disaster', label: 'Thảm họa / Sinh tồn (灾难)'),
    HongguoGenre(slug: 'war', label: 'Chiến tranh / Dân quốc (战争)'),
    HongguoGenre(slug: 'comedy', label: 'Hài hước (喜剧)'),
    HongguoGenre(slug: 'variety', label: 'Giải trí / Show (综艺)'),
  ];

  static const List<HongguoGenre> comicDramaGenres = [
    HongguoGenre(slug: '', label: 'Tất cả Hoạt Hình'),
    HongguoGenre(slug: 'fantasy', label: 'Tu tiên / Huyền huyễn (玄幻)'),
    HongguoGenre(slug: 'creative', label: 'Não động / Hệ thống (脑洞)'),
    HongguoGenre(slug: 'drama', label: 'Chính kịch / Tình cảm (剧情)'),
    HongguoGenre(slug: 'adventure', label: 'Nhiệt huyết / Phiêu lưu (冒险)'),
    HongguoGenre(slug: 'wonder', label: 'Kỳ ảo / Dị giới (奇幻)'),
    HongguoGenre(slug: 'wealthy-family', label: 'Hào môn / Đô thị (豪门)'),
    HongguoGenre(slug: 'apocalypse', label: 'Mạt thế / Sinh tồn (末世)'),
    HongguoGenre(slug: 'sci-fi', label: 'Khoa huyễn (科幻)'),
  ];

  static const List<HongguoGenre> aiDramaGenres = [
    HongguoGenre(slug: '', label: 'Tất cả AI'),
    HongguoGenre(slug: 'fantasy', label: 'Tu tiên / Huyền huyễn (玄幻)'),
    HongguoGenre(slug: 'sci-fi', label: 'Khoa huyễn (科幻)'),
    HongguoGenre(slug: 'wealthy-family', label: 'Hào môn / Tổng tài (豪门)'),
    HongguoGenre(slug: 'apocalypse', label: 'Mạt thế / Sinh tồn (末世)'),
    HongguoGenre(slug: 'creative', label: 'Ý tưởng sáng tạo (脑洞)'),
    HongguoGenre(slug: 'drama', label: 'Chính kịch / Đời thường (剧情)'),
    HongguoGenre(slug: 'wonder', label: 'Kỳ ảo (奇幻)'),
    HongguoGenre(slug: 'adventure', label: 'Phiêu lưu (冒险)'),
  ];

  static String inferSourceCategoryFromRoute(String categoryOrRankSlug) {
    final lower = categoryOrRankSlug.trim().toLowerCase();
    if (lower.contains('real-drama')) return 'category/real-drama';
    if (lower.contains('comic-drama') || lower == 'category/comic') {
      return 'category/comic-drama';
    }
    if (lower.contains('ai-drama')) return 'category/ai-drama';
    return '';
  }

  /// Suy luận kho nội dung ('category/real-drama', 'category/ai-drama', 'category/comic-drama')
  /// từ danh sách `category_id` trong `category_schema` của ByteDance hoặc tag đặc trưng.
  static String inferSourceCategoryFromIds(
    List<String> categoryIds, {
    List<String> tags = const [],
  }) {
    if (tags.contains('真人剧') || tags.contains('短剧')) {
      return 'category/real-drama';
    }
    if (tags.contains('漫剧') || tags.contains('2D漫') || tags.contains('3D漫')) {
      return 'category/comic-drama';
    }
    if (tags.contains('AI剧') || tags.contains('AI短剧')) {
      return 'category/ai-drama';
    }
    for (final raw in categoryIds) {
      final id = int.tryParse(raw.trim());
      if (id == null) continue;
      if ((id >= 5000 && id <= 5459) || (id >= 9160 && id <= 9199)) {
        return 'category/real-drama';
      }
      if ((id >= 5460 && id <= 5869) || (id >= 9380 && id <= 9409)) {
        return 'category/ai-drama';
      }
      if ((id >= 5870 && id <= 6499) || (id >= 9300 && id <= 9379)) {
        return 'category/comic-drama';
      }
    }
    return '';
  }

  static List<HongguoGenre> genresForCategory(String categorySlug) {
    final lower = categorySlug.trim().toLowerCase();
    if (lower == 'category/comic-drama' || lower == 'comic-drama') {
      return comicDramaGenres;
    }
    if (lower == 'category/ai-drama' || lower == 'ai-drama') {
      return aiDramaGenres;
    }
    if (lower == 'category/real-drama' || lower == 'real-drama') {
      return realDramaGenres;
    }
    return const [];
  }

  static bool isHongguoUrl(String input) {
    final lower = input.trim().toLowerCase();
    return lower.contains('hongguoduanju.com') ||
        lower.contains('novelquickapp.com') ||
        lower.contains('fanqiesc.com') ||
        lower.contains('qznovelvod.com') ||
        RegExp(r'series_id=\d{6,}').hasMatch(lower) ||
        (RegExp(r'^\d{15,22}$').hasMatch(lower));
  }

  /// Tự động bóc tách series_id từ URL hoặc chuỗi văn bản chia sẻ
  Future<String> resolveSeriesId(String input) async {
    final clean = NetworkHeaderHelper.extractCleanUrl(input);
    final target = clean.isNotEmpty ? clean : input.trim();

    // 1. Kiểm tra nếu input là ID số thuần tuý
    if (RegExp(r'^\d{15,22}$').hasMatch(target)) {
      return target;
    }

    // 2. Tìm query parameter `series_id=...`
    final seriesMatch = RegExp(r'series_id=(\d{6,})').firstMatch(target);
    if (seriesMatch != null) {
      return seriesMatch.group(1)!;
    }

    // 3. Nếu là link rút gọn của app (novelquickapp.com, v.v.), theo vết chuyển hướng
    try {
      final res = await dio.get<dynamic>(
        target,
        options: Options(
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      final realUrl = res.realUri.toString();

      final m1 = RegExp(r'series_id=(\d{6,})').firstMatch(realUrl);
      if (m1 != null) return m1.group(1)!;

      final m2 = RegExp(r'/player/(\d{6,})').firstMatch(realUrl);
      if (m2 != null) return m2.group(1)!;

      final body = res.data?.toString() ?? '';
      final m3 = RegExp(r'"series_id"\s*:\s*"(\d{6,})"').firstMatch(body);
      if (m3 != null) return m3.group(1)!;
    } catch (_) {}

    // Fallback: tìm bất kỳ chuỗi số 18-20 ký tự nào trong input
    final numMatch = RegExp(r'\b(\d{18,20})\b').firstMatch(input);
    if (numMatch != null) {
      return numMatch.group(1)!;
    }

    throw FormatException('Không tìm thấy mã ID phim Hồng Quả trong liên kết.');
  }

  /// Duyệt phim theo danh mục / thể loại và phân trang
  Future<HongguoBrowseResult> browseList({
    String category = 'category/real-drama',
    String genre = '',
    int page = 1,
  }) async {
    if (category == 'discover') {
      return getRandomRecommendations(genre: genre);
    }

    var url = '$siteOrigin/$category';
    if (genre.isNotEmpty && !category.startsWith('rank/')) {
      url = '$url/$genre';
    }
    if (page > 1) {
      url = '$url?page=$page';
    }

    final res = await dio.get<String>(
      url,
      options: Options(
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    final html = res.data ?? '';

    return parseDramaListHtml(
      html,
      page,
      inferredSourceCategory: inferSourceCategoryFromRoute(category),
    );
  }

  /// Lấy danh sách phim đề xuất mới ngẫu nhiên (Load phim mới)
  Future<HongguoBrowseResult> getRandomRecommendations({
    String? preferredCategory,
    String? genre,
  }) async {
    final rng = Random();

    // 1. Nếu có chỉ định danh mục cụ thể (vd: Người Thật, Phim AI, Hoạt Hình)
    if (preferredCategory != null &&
        preferredCategory.isNotEmpty &&
        !preferredCategory.startsWith('rank/') &&
        preferredCategory != 'discover') {
      final maxRand = (genre != null && genre.isNotEmpty) ? 4 : 5;
      final randomPage = rng.nextInt(maxRand) + 1;
      try {
        var res = await browseList(
          category: preferredCategory,
          genre: genre ?? '',
          page: randomPage,
        );
        if (res.items.isEmpty && randomPage > 1) {
          res = await browseList(
            category: preferredCategory,
            genre: genre ?? '',
            page: 1,
          );
        }
        if (res.items.isNotEmpty) {
          final shuffled = List<HongguoDramaItem>.from(res.items)..shuffle(rng);
          return HongguoBrowseResult(
            items: shuffled,
            currentPage: res.currentPage,
            totalPages: res.totalPages,
            totalItems: res.totalItems,
          );
        }
      } catch (_) {}
    }

    // 2. Nếu ở chế độ Tất cả nhưng có chọn thể loại:
    if (genre != null && genre.isNotEmpty) {
      final candidateCats = <String>[];
      if (realDramaGenres.any((g) => g.slug == genre)) {
        candidateCats.add('category/real-drama');
      }
      if (comicDramaGenres.any((g) => g.slug == genre)) {
        candidateCats.add('category/comic-drama');
      }
      if (aiDramaGenres.any((g) => g.slug == genre)) {
        candidateCats.add('category/ai-drama');
      }
      if (candidateCats.isEmpty) {
        candidateCats.add('category/real-drama');
      }
      final pickedCat = candidateCats[rng.nextInt(candidateCats.length)];
      final randomPage = rng.nextInt(4) + 1;
      try {
        var res = await browseList(
          category: pickedCat,
          genre: genre,
          page: randomPage,
        );
        if (res.items.isEmpty && randomPage > 1) {
          res = await browseList(category: pickedCat, genre: genre, page: 1);
        }
        if (res.items.isNotEmpty) {
          final shuffled = List<HongguoDramaItem>.from(res.items)..shuffle(rng);
          return HongguoBrowseResult(
            items: shuffled,
            currentPage: res.currentPage,
            totalPages: res.totalPages,
            totalItems: res.totalItems,
          );
        }
      } catch (_) {}
    }

    // 3. Nếu không chỉ định thể loại (Đề xuất ngẫu nhiên hoàn toàn):
    final pool = <String>[
      'category/real-drama',
      'category/real-drama',
      'category/comic-drama',
      'category/ai-drama',
      'rank/hot-drama',
      'rank/hot-real-drama',
    ];
    final selectedCat = pool[rng.nextInt(pool.length)];
    final maxPage = selectedCat.startsWith('rank/')
        ? 1
        : (selectedCat == 'category/real-drama' ? 15 : 8);
    final randomPage = rng.nextInt(maxPage) + 1;
    String pickedGenre = '';
    if (selectedCat == 'category/real-drama') {
      final genres = realDramaGenres
          .where((g) => g.slug != 'variety')
          .map((g) => g.slug)
          .toList();
      pickedGenre = genres[rng.nextInt(genres.length)];
    }

    try {
      var res = await browseList(
        category: selectedCat,
        genre: pickedGenre,
        page: randomPage,
      );
      if (res.items.isEmpty && randomPage > 1) {
        res = await browseList(category: selectedCat, genre: pickedGenre, page: 1);
      }
      if (res.items.isNotEmpty) {
        final shuffled = List<HongguoDramaItem>.from(res.items)..shuffle(rng);
        return HongguoBrowseResult(
          items: shuffled,
          currentPage: 1,
          totalPages: 10,
          totalItems: res.totalItems > 0 ? res.totalItems : 240,
        );
      }
    } catch (_) {}

    // Fallback: nếu lỗi trang ngẫu nhiên, lấy trang 1 của real-drama
    return browseList(category: 'category/real-drama', page: 1);
  }

  /// Tìm kiếm phim theo từ khóa (có phân trang từ API mới `/api/search/result`)
  Future<HongguoBrowseResult> searchList(
    String keyword, {
    int page = 1,
  }) async {
    final cleanKw = keyword.trim();
    if (cleanKw.isEmpty) {
      return const HongguoBrowseResult(items: []);
    }

    final safePage = page < 1 ? 1 : page;
    final refererUrl = '$siteOrigin/search/${Uri.encodeComponent(cleanKw)}';

    try {
      final apiRes = await dio.get<dynamic>(
        '$siteOrigin/api/search/result',
        queryParameters: {
          'query': cleanKw,
          if (safePage > 1) 'page': safePage,
        },
        options: Options(
          headers: {
            'Accept': 'application/json, text/plain, */*',
            'Referer': refererUrl,
          },
          validateStatus: (status) => status != null && status < 500,
        ),
      );

      final apiMap = _decodeJsonMap(apiRes.data);
      if (apiRes.statusCode == 200 &&
          apiMap != null &&
          apiMap.containsKey('searchList')) {
        return parseSearchApiJson(apiMap, requestedPage: safePage);
      }
    } catch (_) {}

    // Fallback 1: API gợi ý tìm kiếm (cũng trả về video_data chi tiết, ít bị chặn verify)
    if (safePage == 1) {
      try {
        final sugRes = await dio.get<dynamic>(
          '$siteOrigin/api/search/suggestion',
          queryParameters: {'query': cleanKw},
          options: Options(
            headers: {
              'Accept': 'application/json, text/plain, */*',
              'Referer': refererUrl,
            },
            validateStatus: (status) => status != null && status < 500,
          ),
        );

        final sugMap = _decodeJsonMap(sugRes.data);
        if (sugRes.statusCode == 200 && sugMap != null) {
          final parsedSug = parseSearchApiJson(
            {'searchList': sugMap['suggestionList']},
            requestedPage: 1,
          );
          if (parsedSug.items.isNotEmpty) {
            return parsedSug;
          }
        }
      } catch (_) {}
    }

    // Fallback 2: SSR HTML cũ (nếu site khôi phục SSR)
    final url = safePage > 1 ? '$refererUrl?page=$safePage' : refererUrl;
    final res = await dio.get<String>(
      url,
      options: Options(
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    final html = res.data ?? '';
    return _parseDramaList(html, safePage);
  }

  /// Tìm kiếm phim theo từ khóa
  Future<List<HongguoDramaItem>> search(String keyword) async {
    final result = await searchList(keyword);
    return result.items;
  }

  static final Map<String, HongguoDramaDetail> _detailCache = {};
  static final Map<String, Future<HongguoDramaDetail>> _inFlightDetails = {};

  /// Lấy chi tiết bộ phim và danh sách toàn bộ các tập (có cache trong RAM)
  Future<HongguoDramaDetail> getDramaDetail(
    String seriesId, {
    HongguoDramaItem? fallbackItem,
  }) async {
    final cleanId = await resolveSeriesId(seriesId);
    final cached = _detailCache[cleanId];
    if (cached != null && cached.episodes.isNotEmpty) {
      return _mergeDetailMetadata(cached, fallbackItem);
    }
    if (_inFlightDetails.containsKey(cleanId)) {
      final res = await _inFlightDetails[cleanId]!;
      return _mergeDetailMetadata(res, fallbackItem);
    }

    final future = _fetchDramaDetail(cleanId, fallbackItem: fallbackItem);
    _inFlightDetails[cleanId] = future;
    try {
      final res = await future;
      if (res.episodes.isNotEmpty) {
        _detailCache[cleanId] = res;
      }
      return res;
    } finally {
      _inFlightDetails.remove(cleanId);
    }
  }

  HongguoDramaDetail _mergeDetailMetadata(
    HongguoDramaDetail detail,
    HongguoDramaItem? fallbackItem,
  ) {
    if (fallbackItem == null) return detail;
    final mergedTags = detail.tags.isNotEmpty ? detail.tags : fallbackItem.tags;
    final mergedCatIds = detail.categoryIds.isNotEmpty
        ? detail.categoryIds
        : fallbackItem.categoryIds;
    var mergedSource = detail.sourceCategory.isNotEmpty
        ? detail.sourceCategory
        : fallbackItem.sourceCategory;
    if (mergedSource.isEmpty) {
      mergedSource = inferSourceCategoryFromIds(mergedCatIds, tags: mergedTags);
    }
    return detail.copyWith(
      tags: mergedTags,
      categoryIds: mergedCatIds,
      sourceCategory: mergedSource,
    );
  }

  Future<HongguoDramaDetail> _fetchDramaDetail(
    String cleanId, {
    HongguoDramaItem? fallbackItem,
  }) async {
    // Mở trang player để lấy metadata/vid_list web (nếu có)
    final url = '$siteOrigin/player/$cleanId';
    var html = '';
    Object? webError;
    try {
      final res = await dio.get<String>(url);
      html = res.data ?? '';
    } catch (e) {
      webError = e;
    }

    // Tên phim
    var title = _cleanJsonString(
      _extractMatch(html, r'"series_name"\s*:\s*"([^"]+)"'),
    );
    if (title.isEmpty) {
      title = _cleanJsonString(_extractMatch(html, r'"name"\s*:\s*"([^"]+)"'))
          .replaceAll(RegExp(r'\s*第\d+集.*$'), '');
    }
    if (title.isEmpty && (fallbackItem?.title ?? '').isNotEmpty) {
      title = fallbackItem!.title;
    }

    // Ảnh bìa
    var cover = _normalizeImageUrl(
      _extractMatch(html, r'"series_cover"\s*:\s*"([^"]+)"'),
    );
    if (cover.isEmpty) {
      cover = _normalizeImageUrl(
        _extractMatch(html, r'"image"\s*:\s*"([^"]+)"'),
      );
    }
    if (cover.isEmpty) {
      cover = _normalizeImageUrl(
        _extractMatch(html, r'"thumbnailUrl"\s*:\s*\[\s*"([^"]+)"'),
      );
    }
    if (cover.isEmpty && (fallbackItem?.cover ?? '').isNotEmpty) {
      cover = fallbackItem!.cover;
    }

    // Tóm tắt nội dung
    var intro = _cleanJsonString(
      _extractMatch(html, r'"description"\s*:\s*"([^"]+)"'),
    );
    if (intro.isEmpty && (fallbackItem?.intro ?? '').isNotEmpty) {
      intro = fallbackItem!.intro;
    }

    // Bóc tách thêm tags & sourceCategory từ _ROUTER_DATA nếu có
    final parsedTags = <String>[];
    final parsedCategoryIds = <String>[];
    var parsedSourceCategory = '';
    var expectedEpisodeCount = fallbackItem?.episodeCount ?? 0;
    try {
      final router = _readRouterData(html);
      final loader = router?['loaderData'];
      if (loader is Map) {
        for (final val in loader.values) {
          if (val is Map && val['seriesDetail'] is Map) {
            final sd = Map<String, dynamic>.from(val['seriesDetail'] as Map);
            final dummy = <String>{};
            final parsedItem = _parseDramaItemMap(sd, dummy);
            if (parsedItem != null) {
              parsedTags.addAll(parsedItem.tags);
              parsedCategoryIds.addAll(parsedItem.categoryIds);
              parsedSourceCategory = parsedItem.sourceCategory;
              if (parsedItem.episodeCount > expectedEpisodeCount) {
                expectedEpisodeCount = parsedItem.episodeCount;
              }
            }
            break;
          }
        }
      }
    } catch (_) {}
    final epCntMatch = RegExp(r'"episode_cnt"\s*:\s*(\d+)').firstMatch(html);
    if (epCntMatch != null) {
      final parsedCnt = int.tryParse(epCntMatch.group(1)!) ?? 0;
      if (parsedCnt > expectedEpisodeCount) {
        expectedEpisodeCount = parsedCnt;
      }
    }

    var mergedTags = parsedTags.isNotEmpty
        ? parsedTags
        : (fallbackItem?.tags ?? const <String>[]);
    final mergedCategoryIds = parsedCategoryIds.isNotEmpty
        ? parsedCategoryIds
        : (fallbackItem?.categoryIds ?? const <String>[]);
    var mergedSource = parsedSourceCategory.isNotEmpty
        ? parsedSourceCategory
        : (fallbackItem?.sourceCategory ?? '');

    // Số tập xem được trên nền tảng Web Hồng Quả (mặc định các phim web chỉ mở xem trước 3 tập)
    final accMatch = RegExp(r'"accessible_episode_cnt"\s*:\s*(\d+)')
        .firstMatch(html);
    final accessibleEpisodes = accMatch != null
        ? int.tryParse(accMatch.group(1)!) ?? 3
        : 3;

    // Danh sách tập (vid_list số từ web nếu còn)
    final vidListMatch = RegExp(r'"vid_list"\s*:\s*\[([^\]]*)\]')
        .firstMatch(html);
    final episodes = <HongguoEpisodeItem>[];

    if (vidListMatch != null) {
      final vids = vidListMatch
          .group(1)!
          .split(',')
          .map((s) => s.replaceAll('"', '').trim())
          .where((s) => s.isNotEmpty && RegExp(r'^\d+$').hasMatch(s))
          .toList();

      for (var i = 0; i < vids.length; i++) {
        final epNum = i + 1;
        episodes.add(
          HongguoEpisodeItem(
            index: epNum,
            vid: vids[i],
            title: 'Tập $epNum',
            isAccessible: true, // Mở khóa toàn bộ qua Cloud Resolver
          ),
        );
      }
    }

    // Web hongguoduanju.com mới chỉ nhúng 3 token `v1_...` (không phải item_id số) nên `episodes`
    // sẽ rỗng hoặc thiếu so với `episode_cnt`. Khi đó gọi API mobile `directory/all_items/v/`.
    if (episodes.isEmpty ||
        (expectedEpisodeCount > 1 && episodes.length < expectedEpisodeCount)) {
      final directory = await HongguoLocalEngine.fetchSeriesDirectory(
        cleanId,
        dio: _hasCustomDio ? dio : null,
      );
      if (directory != null && directory.episodes.isNotEmpty) {
        episodes
          ..clear()
          ..addAll(
            directory.episodes.map(
              (ep) => HongguoEpisodeItem(
                index: ep.index,
                vid: ep.vid,
                title: ep.title,
                isAccessible: true,
              ),
            ),
          );
        if (title.isEmpty && directory.title.isNotEmpty) {
          title = directory.title;
        }
        if (cover.isEmpty && directory.cover.isNotEmpty) {
          cover = _normalizeImageUrl(directory.cover);
        }
        if (intro.isEmpty && directory.intro.isNotEmpty) {
          intro = directory.intro;
        }
        if (mergedTags.isEmpty && directory.tags.isNotEmpty) {
          mergedTags = directory.tags;
        }
        if (directory.totalEpisodes > expectedEpisodeCount) {
          expectedEpisodeCount = directory.totalEpisodes;
        }
      }
    }

    if (episodes.isEmpty && html.isEmpty && webError != null) {
      throw webError;
    }

    if (title.isEmpty) {
      title = 'Phim Hồng Quả #$cleanId';
    }
    if (mergedSource.isEmpty) {
      mergedSource = inferSourceCategoryFromIds(
        mergedCategoryIds,
        tags: mergedTags,
      );
    }

    // Nếu không có cả vid_list lẫn directory API, tìm từ các thẻ player links trong trang detail
    if (episodes.isEmpty) {
      final detailUrl = '$siteOrigin/detail?series_id=$cleanId';
      try {
        final dRes = await dio.get<String>(detailUrl);
        final dHtml = dRes.data ?? '';

        final playerLinks = RegExp(r'/player/\d+/(\d+)').allMatches(dHtml);
        var idx = 2;
        episodes.add(
          HongguoEpisodeItem(
            index: 1,
            vid: cleanId,
            title: 'Tập 1',
            isAccessible: true,
          ),
        );
        final seen = <String>{cleanId};

        for (final m in playerLinks) {
          final vid = m.group(1)!;
          if (seen.add(vid)) {
            final epNum = idx++;
            episodes.add(
              HongguoEpisodeItem(
                index: epNum,
                vid: vid,
                title: 'Tập $epNum',
                isAccessible: true,
              ),
            );
          }
        }
      } catch (_) {}
    }

    final totalCount = episodes.length > expectedEpisodeCount
        ? episodes.length
        : (episodes.isNotEmpty ? episodes.length : accessibleEpisodes);

    return HongguoDramaDetail(
      seriesId: cleanId,
      title: title,
      cover: cover,
      intro: intro,
      totalEpisodes: totalCount,
      tags: mergedTags,
      episodes: episodes,
      accessibleEpisodes: episodes.isNotEmpty
          ? episodes.length
          : accessibleEpisodes,
      sourceCategory: mergedSource,
      categoryIds: mergedCategoryIds,
    );
  }

  /// URL Server API trên Hugging Face Spaces (sử dụng Sixgod signing engine)
  static const String hfApiBase = 'https://kietno1-hongqua.hf.space';

  /// Lấy chỉ đường link CDN + contentKey + ladder từ HF `/api/play_info` (không tải MP4 lên HF).
  Future<HongguoVideoInfo> resolveVideoInfoFromHfApi(
    String vid, {
    String? preferredQuality,
    bool preferLowest = false,
    bool forceH264 = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) async {
    final cleanVid = vid.trim();
    if (cleanVid.isEmpty) {
      throw ArgumentError('video_id không được rỗng');
    }
    debugPrint(
      '[HongguoResolver] 🌐 HF+Local: gọi /api/play_info cho $cleanVid...',
    );
    final res = await dio.get<dynamic>(
      '$hfApiBase/api/play_info',
      queryParameters: <String, dynamic>{'video_id': cleanVid},
      options: Options(
        receiveTimeout: const Duration(seconds: 25),
        sendTimeout: const Duration(seconds: 10),
        responseType: ResponseType.json,
      ),
    );
    dynamic body = res.data;
    if (body is String && body.trim().isNotEmpty) {
      body = jsonDecode(body);
    }
    if (body is! Map) {
      throw StateError('Server HF /api/play_info trả về dữ liệu không hợp lệ');
    }
    final map = Map<String, dynamic>.from(body);
    if ((map['code'] ?? -1) != 0) {
      throw StateError(
        map['detail']?.toString() ?? 'Server HF báo lỗi /api/play_info',
      );
    }
    return HongguoLocalEngine.buildVideoInfoFromPlayInfoMap(
      cleanVid,
      map,
      preferredQuality: preferredQuality,
      preferLowest: preferLowest,
      forceH264: forceH264,
      excludedRenditionKeys: excludedRenditionKeys,
    );
  }

  /// Tải MP4 đã giải mã từ HF (`get_play_url` / `/api/stream`) lưu trực tiếp vào cache offline.
  Future<String> downloadFromHfToCache({
    required String seriesId,
    required String vid,
    int episodeIndex = 1,
    void Function(double progress, String status)? onProgress,
    bool forceRedownload = false,
  }) async {
    if (!forceRedownload) {
      final cached = await VideoCacheManager.findCachedFile(
        url: 'hongguo://$vid',
        seriesId: seriesId,
        episodeIndex: episodeIndex,
      );
      if (cached != null && cached.existsSync() && cached.lengthSync() > 1000) {
        return cached.path;
      }
    }

    onProgress?.call(0.05, 'HF đang chuẩn bị & giải mã Tập $episodeIndex...');
    String? hfUrl;
    try {
      hfUrl = await _resolveFromHfApi(vid);
    } catch (_) {
      hfUrl = '$hfApiBase/api/stream?video_id=${Uri.encodeComponent(vid)}';
    }
    hfUrl = (hfUrl != null && hfUrl.startsWith('http'))
        ? hfUrl
        : '$hfApiBase/api/stream?video_id=${Uri.encodeComponent(vid)}';

    final targetFile = await VideoCacheManager.getCachedVideoFile(
      url: hfUrl,
      seriesId: seriesId,
      episodeIndex: episodeIndex,
    );
    final tempFile = File('${targetFile.path}.part');
    if (await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {}
    }

    try {
      await dio.download(
        hfUrl,
        tempFile.path,
        options: Options(
          receiveTimeout: const Duration(minutes: 4),
          sendTimeout: const Duration(seconds: 20),
        ),
        onReceiveProgress: (received, total) {
          if (total > 0) {
            final ratio = (received / total).clamp(0.0, 1.0);
            onProgress?.call(
              0.1 + ratio * 0.9,
              'Đang tải offline Tập $episodeIndex từ HF: ${(ratio * 100).toInt()}%',
            );
          }
        },
      );
      if (!await tempFile.exists() || await tempFile.length() <= 10000) {
        throw StateError('File tải từ HF rỗng hoặc quá nhỏ');
      }
      if (await HongguoCencDecryptor.isCorruptedMp4File(tempFile)) {
        throw const FormatException('File MP4 tải từ HF bị lỗi cấu trúc');
      }
      if (await targetFile.exists()) {
        try {
          await targetFile.delete();
        } catch (_) {}
      }
      await tempFile.rename(targetFile.path);
      await VideoCacheManager.pruneCacheIfNeeded();
      return targetFile.path;
    } catch (e) {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Giải mã video qua Hugging Face Cloud Resolver (Gradio get_play_url)
  Future<String?> _resolveFromHfApi(String vid) async {
    try {
      debugPrint(
        '[HongguoResolver] 🌐 Đang gọi Hugging Face Space giải mã video: $vid...',
      );
      final res = await dio.post(
        '$hfApiBase/gradio_api/call/get_play_url',
        data: {
          'data': [vid],
        },
        options: Options(
          receiveTimeout: const Duration(seconds: 30),
          sendTimeout: const Duration(seconds: 15),
        ),
      );

      final eventId = res.data is Map ? res.data['event_id'] : null;
      if (eventId == null) {
        debugPrint('[HongguoResolver] HF không trả về event_id');
        return null;
      }

      final eventRes = await dio.get<String>(
        '$hfApiBase/gradio_api/call/get_play_url/$eventId',
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 80),
        ),
      );

      final lines = (eventRes.data ?? '').split('\n');
      for (final line in lines) {
        if (line.startsWith('data:')) {
          final jsonStr = line.substring(5).trim();
          final parsed = jsonDecode(jsonStr);
          if (parsed is List && parsed.isNotEmpty) {
            if (parsed[0] is Map) {
              final fileData = parsed[0] as Map;
              final url = fileData['url']?.toString();
              if (url != null && url.startsWith('http')) {
                debugPrint('[HongguoResolver] ✅ HF trả về stream URL: $url');
                return url;
              }
            } else if (parsed[0] == null &&
                parsed.length > 1 &&
                parsed[1] is Map) {
              final err = parsed[1] as Map;
              final errMsg = err['error'] ?? 'Server HF báo lỗi xử lý';
              debugPrint(
                '[HongguoResolver] ❌ Server HF báo lỗi xử lý: $errMsg',
              );
              throw StateError('Server HF báo lỗi: $errMsg');
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[HongguoResolver] ❌ Lỗi kết nối HF Cloud: $e');
      rethrow;
    }
    return null;
  }

  /// Lấy link MP4 công khai không mã hoá từ web player (chỉ có ở tập 1).
  /// Trả về null ngay lập tức nếu episodeIndex > 1 hoặc nếu không có link MP4 công khai.
  /// Tuyệt đối KHÔNG tải file hay gọi HongguoLocalEngine để tránh nghẽn luồng.
  Future<String?> getPublicWebPlayUrl(
    String seriesId,
    String vid, {
    int episodeIndex = 1,
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    // Tập 2 trở đi trên web không bao giờ có link MP4 công khai (được mã hoá DRM),
    // bỏ qua ngay lập tức để chuyển sang Local Streaming Proxy trong 0ms.
    if (episodeIndex > 1) {
      return null;
    }

    final actualVid = (vid.isNotEmpty && vid != seriesId) ? vid : '';
    final candidates = <String>[
      if (vid.isNotEmpty && vid != seriesId)
        '$siteOrigin/player/$seriesId/$vid',
      '$siteOrigin/player/$seriesId',
      if (vid.isNotEmpty && vid != seriesId) '$siteOrigin/player/_/$vid',
    ];

    for (final url in candidates) {
      try {
        final res = await dio.get<String>(
          url,
          options: Options(
            validateStatus: (status) => status != null && status < 400,
            receiveTimeout: timeout,
            sendTimeout: timeout,
          ),
        );
        final html = res.data ?? '';
        final webUrl = _extractBoundWebVideoUrl(
          html,
          seriesId: seriesId,
          videoId: actualVid,
          allowWebV1Ep1: url == '$siteOrigin/player/$seriesId',
        );
        if (webUrl != null && webUrl.isNotEmpty) {
          debugPrint(
            '[HongguoResolver] ⚡ Lấy đúng MP4 công khai web của tập $episodeIndex: $webUrl',
          );
          return webUrl;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Lấy trực tiếp link MP4 của một tập phim để phát hoặc tải về
  Future<String> getEpisodePlayUrl(
    String seriesId,
    String vid, {
    int episodeIndex = 1,
    void Function(double progress, String status)? onProgress,
    bool hfOnly = false,
  }) async {
    final actualVid = (vid.isNotEmpty && vid != seriesId) ? vid : '';

    // 1. Kiểm tra cache trên máy trước (nếu đã tải về thì phát offline ngay lập tức)
    final cached = await VideoCacheManager.findCachedFile(
      url: actualVid.isNotEmpty
          ? '$siteOrigin/player/$seriesId/$actualVid'
          : '$siteOrigin/player/$seriesId',
      seriesId: seriesId,
      episodeIndex: episodeIndex,
    );
    if (cached != null && cached.existsSync() && cached.lengthSync() > 1000) {
      debugPrint(
        '[HongguoResolver] ⚡ Phát hiện file cache nội bộ của tập $episodeIndex: ${cached.path}',
      );
      return cached.path;
    }

    // Chỉ nhận URL web được gắn đúng với series và tập hiện tại.
    final candidates = <String>[
      if (vid.isNotEmpty && vid != seriesId)
        '$siteOrigin/player/$seriesId/$vid',
      if (episodeIndex == 1 || vid.isEmpty || vid == seriesId)
        '$siteOrigin/player/$seriesId',
      if (vid.isNotEmpty && vid != seriesId) '$siteOrigin/player/_/$vid',
    ];

    for (final url in candidates) {
      try {
        final res = await dio.get<String>(
          url,
          options: Options(
            validateStatus: (status) => status != null && status < 400,
            receiveTimeout: const Duration(seconds: 5),
          ),
        );
        final html = res.data ?? '';

        final webUrl = _extractBoundWebVideoUrl(
          html,
          seriesId: seriesId,
          videoId: actualVid,
          allowWebV1Ep1: url == '$siteOrigin/player/$seriesId',
        );
        if (webUrl != null) {
          debugPrint(
            '[HongguoResolver] ⚡ Lấy đúng MP4 công khai của tập $episodeIndex',
          );
          return webUrl;
        }
      } catch (_) {}
    }

    // 4. Giải mã đúng theo chế độ đã chọn (Local / HF+Local / HF) — không tự ý fallback gây trễ.
    if (actualVid.isNotEmpty) {
      final settings = await SettingsRepository.getInstance();
      // hfOnly is used by prefetch warm-up. It must never start several
      // Local Engine downloads in parallel when Hugging Face is unavailable.
      final preferredEngine = hfOnly
          ? 'hf'
          : settings.hongguoVideoResolverEngine;
      debugPrint(
        '[HongguoResolver] ⚡ Chế độ $preferredEngine cho tập $episodeIndex (vid: $actualVid)',
      );

      if (preferredEngine == 'hf') {
        return await downloadFromHfToCache(
          seriesId: seriesId,
          vid: actualVid,
          episodeIndex: episodeIndex,
          onProgress: onProgress,
        );
      }

      if (preferredEngine == 'hf_local') {
        final info = await resolveVideoInfoFromHfApi(actualVid);
        return await HongguoLocalEngine.downloadVideoInfoToCache(
          seriesId: seriesId,
          vid: actualVid,
          info: info,
          episodeIndex: episodeIndex,
          onProgress: (p) => onProgress?.call(
            p,
            'HF+Local đang giải mã tập $episodeIndex: ${(p * 100).toInt()}%',
          ),
        );
      }

      return await HongguoLocalEngine.resolveAndGetPlayableUrl(
        seriesId,
        actualVid,
        episodeIndex: episodeIndex,
        onProgress: (p) => onProgress?.call(
          p,
          'Đang tải & giải mã VIP tập $episodeIndex: ${(p * 100).toInt()}%',
        ),
      );
    }

    if (episodeIndex > 1) {
      throw StateError('Không thể lấy liên kết MP4 cho tập $episodeIndex.');
    }
    throw StateError('Không thể lấy liên kết MP4 cho tập phim này.');
  }

  // ===== CÁC HÀM HELPER PARSE HTML NỘI BỘ =====

  Map<String, dynamic>? _readRouterData(String html) {
    final routerIndex = html.indexOf('_ROUTER_DATA');
    if (routerIndex < 0) return null;
    final equalsIndex = html.indexOf('=', routerIndex);
    final start = html.indexOf('{', equalsIndex);
    if (equalsIndex < 0 || start < 0) return null;

    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < html.length; i++) {
      final char = html[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (char == r'\') {
        escaped = true;
        continue;
      }
      if (char == '"') {
        inString = !inString;
        continue;
      }
      if (inString) continue;
      if (char == '{') depth++;
      if (char == '}' && --depth == 0) {
        final decoded = jsonDecode(html.substring(start, i + 1));
        return decoded is Map<String, dynamic> ? decoded : null;
      }
    }
    return null;
  }

  @visibleForTesting
  String? extractBoundWebVideoUrlForTest(
    String html, {
    required String seriesId,
    required String videoId,
  }) => _extractBoundWebVideoUrl(html, seriesId: seriesId, videoId: videoId);

  String? _extractBoundWebVideoUrl(
    String html, {
    required String seriesId,
    required String videoId,
    bool allowWebV1Ep1 = false,
  }) {
    final router = _readRouterData(html);
    final loaderData = router?['loaderData'];
    if (loaderData is! Map) return null;
    Map? route;
    if (loaderData['player_(series_id)/(vid)/page'] is Map &&
        loaderData['player_(series_id)/(vid)/page']['isSuccess'] != false) {
      route = loaderData['player_(series_id)/(vid)/page'] as Map;
    } else if (loaderData['player_(series_id)/page'] is Map &&
        loaderData['player_(series_id)/page']['isSuccess'] != false) {
      route = loaderData['player_(series_id)/page'] as Map;
    } else {
      for (final val in loaderData.values) {
        if (val is Map &&
            val['seriesDetail'] is Map &&
            val['isSuccess'] != false) {
          route = val;
          break;
        }
      }
    }
    if (route == null) return null;

    final actualSeriesId =
        (route['series_id'] ?? route['seriesDetail']?['series_id'] ?? '')
            .toString();
    final actualVideoId =
        (route['vid'] ?? route['publicVideoSeo']?['itemId'] ?? '').toString();
    final effectiveVideoId =
        (allowWebV1Ep1 && actualVideoId.startsWith('v1_'))
            ? actualVideoId
            : (videoId.isNotEmpty ? videoId : actualVideoId);
    final seriesDetail = route['seriesDetail'];
    final publicSeo = route['publicVideoSeo'];
    if (actualSeriesId != seriesId ||
        seriesDetail is! Map ||
        (seriesDetail['series_id'] ?? '').toString() != actualSeriesId ||
        publicSeo is! Map ||
        publicSeo['available'] != true ||
        (publicSeo['seriesId'] ?? '').toString() != actualSeriesId) {
      return null;
    }
    if (effectiveVideoId.isNotEmpty &&
        actualVideoId.isNotEmpty &&
        actualVideoId != effectiveVideoId) {
      return null;
    }

    bool matchesCurrentPlayer(dynamic value) {
      final uri = Uri.tryParse(value?.toString() ?? '');
      if (uri == null ||
          uri.userInfo.isNotEmpty ||
          !(uri.host == 'hongguoduanju.com' ||
              uri.host.endsWith('.hongguoduanju.com'))) {
        return false;
      }
      return uri.path == '/player/$actualSeriesId/$effectiveVideoId' ||
          uri.path == '/player/$actualSeriesId' ||
          uri.path == '/player/_/$effectiveVideoId';
    }

    final scripts = RegExp(
      r'<script\b([^>]*)>([\s\S]*?)<\/script\s*>',
      caseSensitive: false,
    ).allMatches(html);
    for (final script in scripts) {
      final attributes = script.group(1) ?? '';
      if (!RegExp(
        r'''\btype\s*=\s*["']application/ld\+json["']''',
        caseSensitive: false,
      ).hasMatch(attributes)) {
        continue;
      }
      try {
        final video = jsonDecode(script.group(2) ?? '');
        if (video is! Map ||
            video['@type'] != 'VideoObject' ||
            !matchesCurrentPlayer(video['url']) ||
            (video['@id'] != null && !matchesCurrentPlayer(video['@id']))) {
          continue;
        }
        final normalized = (video['contentUrl'] ?? '')
            .toString()
            .replaceAll(r'\u002F', '/')
            .replaceAll(r'\u0026', '&')
            .replaceAll('&amp;', '&')
            .replaceAll(
              RegExp(r'([?&])Range=[^&]*', caseSensitive: false),
              r'$1',
            )
            .replaceAll(RegExp(r'[?&]$'), '');
        final mediaUri = Uri.tryParse(normalized);
        if (mediaUri != null &&
            const ['http', 'https'].contains(mediaUri.scheme) &&
            mediaUri.host.isNotEmpty &&
            mediaUri.userInfo.isEmpty) {
          return mediaUri.toString();
        }
      } catch (_) {}
    }
    return null;
  }

  HongguoBrowseResult _parseDramaList(String html, int requestedPage) {
    return parseDramaListHtml(html, requestedPage);
  }

  /// Parse HTML trang danh mục / thể loại / bảng xếp hạng (`_ROUTER_DATA` và DOM fallback).
  static HongguoBrowseResult parseDramaListHtml(
    String html,
    int requestedPage, {
    String inferredSourceCategory = '',
  }) {
    final items = <HongguoDramaItem>[];
    final seen = <String>{};
    var pageNum = requestedPage;
    var totalPages = 1;
    var totalItems = 0;

    // Cách 1: Parse từ _ROUTER_DATA JSON nhúng trong SSR HTML (chứa series_name, cover HD, vid_list, tags, rank...)
    final routerIdx = html.indexOf('_ROUTER_DATA');
    if (routerIdx != -1) {
      try {
        final eqIdx = html.indexOf('=', routerIdx);
        final braceStart = html.indexOf('{', eqIdx);
        if (braceStart != -1) {
          var depth = 0;
          var inString = false;
          var escape = false;
          var braceEnd = -1;
          for (var i = braceStart; i < html.length; i++) {
            final c = html[i];
            if (escape) {
              escape = false;
              continue;
            }
            if (c == '\\') {
              escape = true;
              continue;
            }
            if (c == '"') {
              inString = !inString;
              continue;
            }
            if (!inString) {
              if (c == '{') depth++;
              if (c == '}') {
                depth--;
                if (depth == 0) {
                  braceEnd = i;
                  break;
                }
              }
            }
          }

          if (braceEnd != -1) {
            final jsonStr = html.substring(braceStart, braceEnd + 1);
            final map = jsonDecode(jsonStr) as Map<String, dynamic>;
            final loaderData = map['loaderData'] as Map<String, dynamic>?;

            void processList(dynamic list) {
              if (list is! List) return;
              for (final raw in list) {
                if (raw is! Map) continue;
                final item = _parseDramaItemMap(
                  Map<String, dynamic>.from(raw),
                  seen,
                  inferredSourceCategory: inferredSourceCategory,
                );
                if (item != null) {
                  items.add(item);
                }
              }
            }

            loaderData?.forEach((_, routeData) {
              if (routeData is Map<String, dynamic>) {
                processList(routeData['recommendList']);
                processList(routeData['dramaList']);
                processList(routeData['searchList']);
                processList(routeData['rankList']);

                final pagination = routeData['pagination'];
                if (pagination is Map<String, dynamic>) {
                  totalPages =
                      int.tryParse(
                        (pagination['totalPages'] ?? 1).toString(),
                      ) ??
                      totalPages;
                  totalItems =
                      int.tryParse((pagination['total'] ?? 0).toString()) ??
                      totalItems;
                  pageNum =
                      int.tryParse(
                        (pagination['pageNum'] ?? pageNum).toString(),
                      ) ??
                      pageNum;
                }

                final content = routeData['content'];
                if (content is Map<String, dynamic>) {
                  processList(content['recommendList']);
                  processList(content['dramaList']);
                  processList(content['rankList']);
                }
              }
            });
          }
        }
      } catch (_) {}
    }

    // Cách 2: Parse từ HTML DOM links nếu SSR JSON chưa bắt hết
    if (items.isEmpty) {
      final linkCards = RegExp(
        r'<a[^>]+href="[^"]*series_id=(\d+)[^"]*"[^>]*>([\s\S]*?)<\/a>',
      ).allMatches(html);

      for (final card in linkCards) {
        final sid = card.group(1)!;
        if (!seen.add(sid)) continue;

        final content = card.group(2)!;
        var title = _extractMatch(content, r'alt="([^"]+)"').isNotEmpty
            ? _extractMatch(content, r'alt="([^"]+)"')
            : _stripHtml(content);
        title = _cleanDramaTitle(title);

        var cover = '';
        final imgMatches = RegExp(r'(?:src|srcSet|srcset)="([^"]+)"')
            .allMatches(content);
        for (final im in imgMatches) {
          var u = im.group(1)!.trim();
          if (u.contains('empty_play') || u.endsWith('.svg')) continue;
          if (u.contains(' ')) u = u.split(' ').first;
          u = _normalizeImageUrl(u);
          if (u.isNotEmpty) {
            cover = u;
            break;
          }
        }

        final epText = _extractMatch(content, r'全(\d+)集');
        final epCount = int.tryParse(epText) ?? 0;

        if (title.isNotEmpty) {
          items.add(
            HongguoDramaItem(
              seriesId: sid,
              title: title,
              cover: cover,
              episodeCount: epCount,
              sourceCategory: inferredSourceCategory,
            ),
          );
        }
      }
    }

    // Pagination
    if (totalItems == 0) totalItems = items.length;
    if (totalPages <= 1) {
      final paginationMatch = RegExp(
        r'"pagination"\s*:\s*\{[^}]*"total"\s*:\s*(\d+)[^}]*"pageNum"\s*:\s*(\d+)[^}]*"totalPages"\s*:\s*(\d+)',
      ).firstMatch(html);

      if (paginationMatch != null) {
        totalItems = int.tryParse(paginationMatch.group(1)!) ?? totalItems;
        pageNum = int.tryParse(paginationMatch.group(2)!) ?? pageNum;
        totalPages = int.tryParse(paginationMatch.group(3)!) ?? totalPages;
      } else {
        // Bóc tách số trang nếu SSR không trả JSON pagination (như trang bảng xếp hạng rank/hot-drama)
        final pageLinks = RegExp(r'[?&]page=(\d+)').allMatches(html);
        if (pageLinks.isNotEmpty) {
          var maxP = 1;
          for (final m in pageLinks) {
            final p = int.tryParse(m.group(1)!) ?? 1;
            if (p > maxP) maxP = p;
          }
          totalPages = max(maxP, requestedPage);
          totalItems = maxP * items.length;
        }
      }
    }

    return HongguoBrowseResult(
      items: items,
      currentPage: pageNum,
      totalPages: totalPages > 0 ? totalPages : 1,
      totalItems: totalItems,
    );
  }

  /// Parse dữ liệu JSON từ API `/api/search/result` (hoặc `/api/search/suggestion`)
  static HongguoBrowseResult parseSearchApiJson(
    Map<String, dynamic> data, {
    int requestedPage = 1,
  }) {
    final items = <HongguoDramaItem>[];
    final seen = <String>{};

    final rawList = data['searchList'];
    if (rawList is List) {
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final entry = Map<String, dynamic>.from(raw);

        final videoData = entry['video_data'];
        if (videoData is Map) {
          final parsed = _parseDramaItemMap(
            Map<String, dynamic>.from(videoData),
            seen,
            fallbackTitle: (entry['name'] ?? '').toString(),
          );
          if (parsed != null) items.add(parsed);
        } else if (entry['series_id'] != null) {
          final parsed = _parseDramaItemMap(entry, seen);
          if (parsed != null) items.add(parsed);
        }

        // Kết quả diễn viên (doc_type == 46) trả danh sách phim trong video_list
        final videoList = entry['video_list'];
        if (videoList is List) {
          for (final sub in videoList) {
            if (sub is! Map) continue;
            final parsed = _parseDramaItemMap(
              Map<String, dynamic>.from(sub),
              seen,
            );
            if (parsed != null) items.add(parsed);
          }
        }
      }
    }

    final pageNum =
        int.tryParse((data['pageNum'] ?? requestedPage).toString()) ??
        requestedPage;
    var totalPages = int.tryParse((data['totalPages'] ?? 1).toString()) ?? 1;
    final hasMore = data['hasMore'] == true;
    if (totalPages <= 1 && hasMore) {
      totalPages = pageNum + 1;
    }
    final totalItems =
        int.tryParse((data['totalCount'] ?? items.length).toString()) ??
        items.length;

    return HongguoBrowseResult(
      items: items,
      currentPage: pageNum > 0 ? pageNum : requestedPage,
      totalPages: totalPages > 0 ? totalPages : 1,
      totalItems: totalItems,
    );
  }

  static Map<String, dynamic>? _decodeJsonMap(dynamic rawData) {
    if (rawData is Map<String, dynamic>) return rawData;
    if (rawData is Map) return Map<String, dynamic>.from(rawData);
    if (rawData is String) {
      final trimmed = rawData.trim();
      if (!trimmed.startsWith('{')) return null;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) return decoded;
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  /// Phân tích một JSON map phim từ web SSR hoặc ByteDance App API thành [HongguoDramaItem].
  static HongguoDramaItem? parseDramaItemMap(
    Map<String, dynamic> raw,
    Set<String> seen, {
    String fallbackTitle = '',
    String inferredSourceCategory = '',
  }) => _parseDramaItemMap(
    raw,
    seen,
    fallbackTitle: fallbackTitle,
    inferredSourceCategory: inferredSourceCategory,
  );

  static HongguoDramaItem? _parseDramaItemMap(
    Map<String, dynamic> raw,
    Set<String> seen, {
    String fallbackTitle = '',
    String inferredSourceCategory = '',
  }) {
    var sid = (raw['series_id'] ?? raw['seriesId'] ?? '').toString().trim();
    if (sid.isEmpty) {
      final rawId = (raw['id'] ?? '').toString().trim();
      if (RegExp(r'^\d{6,}$').hasMatch(rawId)) {
        sid = rawId;
      }
    }
    if (sid.isEmpty || !seen.add(sid)) return null;

    final rawTitle =
        (raw['series_name'] ??
                raw['seriesName'] ??
                raw['series_title'] ??
                raw['seriesTitle'] ??
                raw['book_name'] ??
                raw['title'] ??
                raw['name'] ??
                fallbackTitle)
            .toString();
    final title = _cleanDramaTitle(rawTitle);
    if (title.isEmpty) return null;

    final cover = _normalizeImageUrl(
      (raw['series_cover'] ??
              raw['seriesCover'] ??
              raw['cover'] ??
              raw['cover_url'] ??
              raw['thumb_url'] ??
              raw['image'] ??
              '')
          .toString(),
    );

    final epCount =
        int.tryParse(
          (raw['episode_cnt'] ??
                  raw['episode_count'] ??
                  raw['total_episode_cnt'] ??
                  raw['series_episode_cnt'] ??
                  raw['episodeCount'] ??
                  0)
              .toString(),
        ) ??
        0;
    final intro = _cleanJsonString(
      (raw['series_intro'] ??
              raw['video_desc'] ??
              raw['abstract'] ??
              raw['intro'] ??
              raw['description'] ??
              '')
          .toString(),
    );

    final tags = <String>[];
    final seenTags = <String>{};
    final categoryIds = <String>[];
    final seenCategoryIds = <String>{};

    void addTagAndId(dynamic nameVal, dynamic idVal) {
      final cleanName = _cleanJsonString((nameVal ?? '').toString());
      if (cleanName.isNotEmpty && cleanName != 'null' && seenTags.add(cleanName)) {
        tags.add(cleanName);
      }
      final cleanId = (idVal ?? '').toString().trim();
      if (cleanId.isNotEmpty &&
          cleanId != '0' &&
          cleanId != 'null' &&
          seenCategoryIds.add(cleanId)) {
        categoryIds.add(cleanId);
      }
    }

    final rawTags = raw['tags'];
    if (rawTags is List) {
      for (final t in rawTags) {
        addTagAndId(t, null);
      }
    }
    final rawCats = raw['category_list'];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is Map) {
          addTagAndId(c['name'], c['category_id'] ?? c['id']);
        }
      }
    }

    final rawSchema = raw['category_schema'];
    List? schemaList;
    if (rawSchema is List) {
      schemaList = rawSchema;
    } else if (rawSchema is String && rawSchema.trim().startsWith('[')) {
      try {
        final decoded = jsonDecode(rawSchema);
        if (decoded is List) schemaList = decoded;
      } catch (_) {}
    }
    if (schemaList != null) {
      for (final entry in schemaList) {
        if (entry is Map) {
          addTagAndId(entry['name'], entry['category_id'] ?? entry['id']);
        }
      }
    }

    final statusTags = <String>[];
    final rawStatusTags = raw['statusTags'];
    if (rawStatusTags is List) {
      for (final st in rawStatusTags) {
        final clean = _cleanJsonString(st.toString());
        if (clean.isNotEmpty) statusTags.add(clean);
      }
    }
    final tagInfoText = _cleanJsonString(
      (raw['tag_info'] is Map ? (raw['tag_info'] as Map)['text'] : '').toString(),
    );
    if (tagInfoText.isNotEmpty && !statusTags.contains(tagInfoText)) {
      statusTags.add(tagInfoText);
    }

    final vidList = <String>[];
    final rawVids = raw['vid_list'] ?? raw['episodeVids'];
    if (rawVids is List) {
      vidList.addAll(
        rawVids
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty && RegExp(r'^\d+$').hasMatch(s)),
      );
    }
    if (vidList.isEmpty) {
      final firstVid = (raw['first_vid'] ?? raw['vid'] ?? '').toString().trim();
      if (RegExp(r'^\d+$').hasMatch(firstVid)) {
        vidList.add(firstVid);
      }
    }

    final metricText = _cleanJsonString(
      (raw['primaryMetricText'] ??
              raw['heatText'] ??
              raw['scoreText'] ??
              raw['favorite_text'] ??
              raw['favoriteText'] ??
              raw['like_text'] ??
              raw['likeText'] ??
              raw['read_cnt_text'] ??
              '')
          .toString(),
    );
    final rankVal = int.tryParse((raw['rank'] ?? '').toString());

    var resolvedSource = inferredSourceCategory;
    if (resolvedSource.isEmpty) {
      resolvedSource = inferSourceCategoryFromIds(categoryIds, tags: tags);
    }

    return HongguoDramaItem(
      seriesId: sid,
      title: title,
      cover: cover,
      episodeCount: epCount,
      tags: tags,
      intro: intro,
      vidList: vidList,
      metricText: metricText,
      rank: rankVal,
      statusTags: statusTags,
      sourceCategory: resolvedSource,
      categoryIds: categoryIds,
    );
  }

  static String _extractMatch(String text, String pattern) {
    final m = RegExp(pattern).firstMatch(text);
    return m?.group(1) ?? '';
  }

  static String _cleanJsonString(String raw) {
    return raw
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\/', '/')
        .replaceAll('&amp;', '&')
        .trim();
  }

  static String _normalizeImageUrl(String raw) {
    var clean = _cleanJsonString(raw);
    if (clean.isEmpty || clean.contains('empty_play')) return '';
    if (clean.startsWith('//')) {
      clean = 'https:$clean';
    } else if (clean.startsWith('http://')) {
      clean = clean.replaceFirst('http://', 'https://');
    }
    return clean;
  }

  static String _cleanDramaTitle(String raw) {
    return _cleanJsonString(raw).replaceAll(RegExp(r'封面$'), '').trim();
  }

  static String _stripHtml(String html) {
    return html.replaceAll(RegExp(r'<[^>]*>'), '').trim();
  }
}
