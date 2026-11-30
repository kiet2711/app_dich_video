import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/history_item.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/history_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ksub_history_vietsub_');
    SharedPreferences.setMockInitialValues({});
    HistoryRepository.historyNotifier.value = const [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          return tempDir.path;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  SubtitleDocument buildVietsubDoc() => SubtitleDocument([
    SubtitleItem(
      id: 1,
      startMs: 0,
      endMs: 2500,
      originalText: '你好',
      translatedText: 'Xin chào',
    ),
  ]);

  group('HistoryItem source classification', () {
    test('detects Bilibili even when title has - Tập N without seriesId', () {
      final bili = HistoryItem(
        id: '1',
        title: 'Hoạt hình hay - Tập 2',
        videoPath: 'https://www.bilibili.com/video/BV1xx411c7mD',
        srtPath: '',
        timestamp: 1000,
        durationMs: 120000,
      );
      expect(bili.isBilibiliSource, isTrue);
      expect(bili.isHongguoSource, isFalse);
    });

    test('detects Hongguo when seriesId is set', () {
      final hg = HistoryItem(
        id: '2',
        title: 'Phim ngắn - Tập 14',
        videoPath: 'https://example.com/stream.m3u8',
        srtPath: '',
        timestamp: 1000,
        durationMs: 90000,
        seriesId: '7711540627023875097',
        episodeIndex: 14,
      );
      expect(hg.isHongguoSource, isTrue);
      expect(hg.isBilibiliSource, isFalse);
    });
  });

  group('Vietsub-only persistence policy (Bilibili exempt)', () {
    test('skips saving empty non-Bilibili Hongguo and local videos', () async {
      final repo = await HistoryRepository.getInstance();

      await repo.saveHistory(
        videoPath: 'https://v3-hongguo.bytecdn.cn/ep14.mp4',
        title: 'Drama Test - Tập 14',
        document: SubtitleDocument(),
        durationMs: 90000,
        lastPositionMs: 7000,
        seriesId: 'series_771',
        episodeIndex: 14,
      );

      await repo.saveHistory(
        videoPath: '${tempDir.path}/local_sample.mp4',
        title: 'Video ngoài',
        document: SubtitleDocument(),
        durationMs: 60000,
        lastPositionMs: 5000,
      );

      expect(repo.getHistory(), isEmpty);
      expect(HistoryRepository.historyNotifier.value, isEmpty);
    });

    test('keeps allowing un-subbed Bilibili playback history', () async {
      final repo = await HistoryRepository.getInstance();

      const biliUrl = 'https://www.bilibili.com/video/BV1xx411c7mD';
      await repo.updatePlaybackPositionForVideo(
        videoPath: biliUrl,
        positionMs: 15000,
        durationMs: 120000,
        title: 'Bilibili Sample',
        createIfMissing: true,
      );

      final items = repo.getHistory();
      expect(items, hasLength(1));
      expect(items.first.isBilibiliSource, isTrue);
      expect(items.first.sentenceCount, 0);
      expect(items.first.lastPositionMs, 15000);
    });

    test('saves Vietsubbed Hongguo episode and updates progress cleanly', () async {
      final repo = await HistoryRepository.getInstance();

      await repo.saveHistory(
        videoPath: 'https://v3-hongguo.bytecdn.cn/ep14.mp4',
        title: 'Drama Test - Tập 14',
        document: buildVietsubDoc(),
        durationMs: 90000,
        lastPositionMs: 4000,
        seriesId: 'series_771',
        episodeIndex: 14,
      );

      // Re-saving empty doc must never overwrite an already Vietsubbed entry.
      await repo.saveHistory(
        videoPath: 'https://v3-hongguo.bytecdn.cn/ep14.mp4',
        title: 'Drama Test - Tập 14',
        document: SubtitleDocument(),
        seriesId: 'series_771',
        episodeIndex: 14,
      );

      final updatedSubbed = await repo.updateSeriesPlaybackPosition(
        seriesId: 'series_771',
        episodeIndex: 14,
        positionMs: 25000,
        durationMs: 90000,
      );
      final updatedUnsubbedEp = await repo.updateSeriesPlaybackPosition(
        seriesId: 'series_771',
        episodeIndex: 15,
        positionMs: 12000,
        durationMs: 90000,
      );

      expect(updatedSubbed, isTrue);
      expect(updatedUnsubbedEp, isFalse);

      final items = repo.getHistory();
      expect(items, hasLength(1));
      expect(items.first.extractedEpisodeIndex, 14);
      expect(items.first.sentenceCount, 1);
      expect(items.first.lastPositionMs, 25000);
    });

    test('purges stale un-subbed non-Bilibili items on getInstance while keeping Bilibili', () async {
      final legacyItems = [
        HistoryItem(
          id: 'hg_unsub_13',
          title: 'Phim Ngắn - Tập 13',
          videoPath: 'https://example.com/hg13.mp4',
          srtPath: '',
          timestamp: 1000,
          durationMs: 90000,
          sentenceCount: 0,
          seriesId: 'hg_1',
          episodeIndex: 13,
        ).toJson(),
        HistoryItem(
          id: 'hg_unsub_14',
          title: 'Phim Ngắn - Tập 14',
          videoPath: 'https://example.com/hg14.mp4',
          srtPath: '',
          timestamp: 2000,
          durationMs: 90000,
          sentenceCount: 0,
          seriesId: 'hg_1',
          episodeIndex: 14,
        ).toJson(),
        HistoryItem(
          id: 'hg_subbed_1',
          title: 'Phim Khác - Tập 1',
          videoPath: 'https://example.com/hg2_1.mp4',
          srtPath: '${tempDir.path}/sub_1.srt',
          timestamp: 3000,
          durationMs: 90000,
          sentenceCount: 12,
          seriesId: 'hg_2',
          episodeIndex: 1,
        ).toJson(),
        HistoryItem(
          id: 'bili_unsub',
          title: 'Bilibili Raw',
          videoPath: 'https://www.bilibili.com/video/BV1ab411c7xy',
          srtPath: '',
          timestamp: 4000,
          durationMs: 120000,
          sentenceCount: 0,
        ).toJson(),
        HistoryItem(
          id: 'local_unsub',
          title: 'Clip Thô',
          videoPath: '${tempDir.path}/raw.mp4',
          srtPath: '',
          timestamp: 5000,
          durationMs: 60000,
          sentenceCount: 0,
        ).toJson(),
      ];

      SharedPreferences.setMockInitialValues({
        'ksub_history': jsonEncode(legacyItems),
      });

      final repo = await HistoryRepository.getInstance();
      final remaining = repo.getHistory();

      expect(remaining.map((e) => e.id).toSet(), {'hg_subbed_1', 'bili_unsub'});
      expect(
        HistoryRepository.historyNotifier.value.map((e) => e.id).toSet(),
        {'hg_subbed_1', 'bili_unsub'},
      );
    });
  });
}
