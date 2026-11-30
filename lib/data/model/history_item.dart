class HistoryItem {
  final String id;
  final String title;
  final String? originalTitle;
  final String? translatedTitle;
  final String videoPath;
  final String srtPath;
  final String? documentPath;
  final int timestamp;
  final int durationMs;
  final int sentenceCount;
  final String? ttsVoice;
  final String? docKey;
  final int lastPositionMs;
  final int? lastWatchedAt;

  // Thuộc tính phục vụ ảnh bìa & gom nhóm phim bộ (Hồng Quả, Bilibili, Short Drama)
  final String? seriesId;
  final String? seriesCover;
  final int? episodeIndex;
  final int? totalEpisodes;
  final bool isOnlineStream;

  String? get coverUrl => seriesCover;

  const HistoryItem({
    required this.id,
    required this.title,
    this.originalTitle,
    this.translatedTitle,
    required this.videoPath,
    required this.srtPath,
    this.documentPath,
    required this.timestamp,
    required this.durationMs,
    this.sentenceCount = 0,
    this.ttsVoice,
    this.docKey,
    this.lastPositionMs = 0,
    this.lastWatchedAt,
    this.seriesId,
    this.seriesCover,
    this.episodeIndex,
    this.totalEpisodes,
    this.isOnlineStream = false,
  });

  static final RegExp _bilibiliBvPattern = RegExp(
    r'(?:^|[\/\?&=#_\s\[])BV1[0-9a-zA-Z]{9}(?:[\/\?&=#_\s\]\.]|$)',
    caseSensitive: false,
  );
  static final RegExp _bilibiliAvPattern = RegExp(
    r'(?:^|[\/\?&=#])av\d+(?:[\/\?&=#]|$)',
    caseSensitive: false,
  );
  static final RegExp _hongguoHostPattern = RegExp(
    r'(hongguo|novelfm|fanqie|fqnovel|pull-hls|v\d+-hongguo)',
    caseSensitive: false,
  );

  static bool _hasExplicitHongguoSignal({
    required String videoPath,
    String id = '',
    String? seriesId,
  }) {
    if (seriesId != null && seriesId.trim().isNotEmpty) return true;
    final vp = videoPath.toLowerCase();
    final lowerId = id.toLowerCase();
    return vp.startsWith('hg_') ||
        lowerId.startsWith('hg_') ||
        _hongguoHostPattern.hasMatch(vp) ||
        _hongguoHostPattern.hasMatch(lowerId);
  }

  /// Nguồn mục lịch sử có thuộc Bilibili hay không.
  static bool isBilibiliEntry({
    required String videoPath,
    String id = '',
    String title = '',
    String? seriesId,
  }) {
    if (_hasExplicitHongguoSignal(
      videoPath: videoPath,
      id: id,
      seriesId: seriesId,
    )) {
      return false;
    }
    final lowerPath = videoPath.toLowerCase();
    final lowerId = id.toLowerCase();
    final lowerTitle = title.toLowerCase();
    if (lowerPath.contains('bilibili.com') ||
        lowerPath.contains('b23.tv') ||
        lowerPath.contains('bilivideo') ||
        lowerPath.contains('hdslb') ||
        lowerPath.contains('bilibili') ||
        lowerPath.contains('bili_') ||
        lowerId.contains('bili_') ||
        lowerId.contains('bilibili') ||
        lowerTitle.contains('[bili]')) {
      return true;
    }
    return _bilibiliBvPattern.hasMatch(videoPath) ||
        _bilibiliBvPattern.hasMatch(id) ||
        _bilibiliBvPattern.hasMatch(title) ||
        _bilibiliAvPattern.hasMatch(videoPath);
  }

  /// Nguồn mục lịch sử có thuộc Hongguo (phim ngắn) hay không.
  static bool isHongguoEntry({
    required String videoPath,
    String id = '',
    String title = '',
    String? seriesId,
  }) {
    if (isBilibiliEntry(
      videoPath: videoPath,
      id: id,
      title: title,
      seriesId: seriesId,
    )) {
      return false;
    }
    if (_hasExplicitHongguoSignal(
      videoPath: videoPath,
      id: id,
      seriesId: seriesId,
    )) {
      return true;
    }
    return RegExp(r'-\s*Tập\s*\d+', caseSensitive: false).hasMatch(title);
  }

  /// Có thuộc Hongguo hay không.
  bool get isHongguoSource => isHongguoEntry(
        videoPath: videoPath,
        id: id,
        title: title,
        seriesId: seriesId,
      );

  /// Có thuộc Bilibili hay không.
  bool get isBilibiliSource => isBilibiliEntry(
        videoPath: videoPath,
        id: id,
        title: title,
        seriesId: seriesId,
      );

  /// Đã có ít nhất 1 câu phụ đề Vietsub hay chưa.
  bool get hasVietsub => sentenceCount > 0;

  bool get isSeriesEpisode {
    if (seriesId != null && seriesId!.isNotEmpty) return true;
    return RegExp(r'-\s*Tập\s*\d+', caseSensitive: false).hasMatch(title);
  }

  String get extractedSeriesTitle {
    final match = RegExp(
      r'^(.*?)\s*-\s*Tập\s*\d+',
      caseSensitive: false,
    ).firstMatch(title);
    if (match != null) {
      return match.group(1)!.trim();
    }
    return title.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '').trim();
  }

  int get extractedEpisodeIndex {
    if (episodeIndex != null && episodeIndex! > 0) return episodeIndex!;
    final match = RegExp(
      r'Tập\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(title);
    if (match != null) {
      return int.tryParse(match.group(1)!) ?? 1;
    }
    return 1;
  }

  /// Tiêu đề gốc (tiếng Trung hoặc nguyên bản)
  String get displayOriginalTitle {
    if (originalTitle != null && originalTitle!.trim().isNotEmpty) {
      return originalTitle!.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '').trim();
    }
    return title.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '').trim();
  }

  /// Tiêu đề đã dịch sang tiếng Việt (nếu có)
  String? get displayTranslatedTitle {
    if (translatedTitle != null && translatedTitle!.trim().isNotEmpty) {
      return translatedTitle!.replaceAll(RegExp(r'\.mp4$', caseSensitive: false), '').trim();
    }
    return null;
  }

  HistoryItem copyWith({
    String? id,
    String? title,
    String? originalTitle,
    String? translatedTitle,
    String? videoPath,
    String? srtPath,
    String? documentPath,
    int? timestamp,
    int? durationMs,
    int? sentenceCount,
    String? ttsVoice,
    String? docKey,
    int? lastPositionMs,
    int? lastWatchedAt,
    String? seriesId,
    String? seriesCover,
    String? coverUrl,
    int? episodeIndex,
    int? totalEpisodes,
    bool? isOnlineStream,
  }) {
    return HistoryItem(
      id: id ?? this.id,
      title: title ?? this.title,
      originalTitle: originalTitle ?? this.originalTitle,
      translatedTitle: translatedTitle ?? this.translatedTitle,
      videoPath: videoPath ?? this.videoPath,
      srtPath: srtPath ?? this.srtPath,
      documentPath: documentPath ?? this.documentPath,
      timestamp: timestamp ?? this.timestamp,
      durationMs: durationMs ?? this.durationMs,
      sentenceCount: sentenceCount ?? this.sentenceCount,
      ttsVoice: ttsVoice ?? this.ttsVoice,
      docKey: docKey ?? this.docKey,
      lastPositionMs: lastPositionMs ?? this.lastPositionMs,
      lastWatchedAt: lastWatchedAt ?? this.lastWatchedAt,
      seriesId: seriesId ?? this.seriesId,
      seriesCover: coverUrl ?? seriesCover ?? this.seriesCover,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      isOnlineStream: isOnlineStream ?? this.isOnlineStream,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (originalTitle != null) 'originalTitle': originalTitle,
    if (translatedTitle != null) 'translatedTitle': translatedTitle,
    'videoPath': videoPath,
    'srtPath': srtPath,
    'documentPath': documentPath,
    'timestamp': timestamp,
    'durationMs': durationMs,
    'sentenceCount': sentenceCount,
    if (ttsVoice != null) 'ttsVoice': ttsVoice,
    if (docKey != null) 'docKey': docKey,
    'lastPositionMs': lastPositionMs,
    if (lastWatchedAt != null) 'lastWatchedAt': lastWatchedAt,
    if (seriesId != null) 'seriesId': seriesId,
    if (seriesCover != null) 'seriesCover': seriesCover,
    if (episodeIndex != null) 'episodeIndex': episodeIndex,
    if (totalEpisodes != null) 'totalEpisodes': totalEpisodes,
    if (isOnlineStream) 'isOnlineStream': true,
  };

  factory HistoryItem.fromJson(Map<String, dynamic> json) => HistoryItem(
    id: json['id'] as String,
    title: json['title'] as String,
    originalTitle: json['originalTitle'] as String?,
    translatedTitle: json['translatedTitle'] as String?,
    videoPath: json['videoPath'] as String,
    srtPath: json['srtPath'] as String,
    documentPath: json['documentPath'] as String?,
    timestamp: json['timestamp'] as int,
    durationMs: json['durationMs'] as int? ?? 0,
    sentenceCount: json['sentenceCount'] as int? ?? 0,
    ttsVoice: json['ttsVoice'] as String?,
    docKey: json['docKey'] as String?,
    lastPositionMs: json['lastPositionMs'] as int? ?? 0,
    lastWatchedAt: json['lastWatchedAt'] as int?,
    seriesId: json['seriesId'] as String?,
    seriesCover: (json['seriesCover'] ?? json['coverUrl']) as String?,
    episodeIndex: json['episodeIndex'] as int?,
    totalEpisodes: json['totalEpisodes'] as int?,
    isOnlineStream: json['isOnlineStream'] as bool? ?? false,
  );
}
