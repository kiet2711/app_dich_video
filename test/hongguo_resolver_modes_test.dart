import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ksub/data/repository/history_repository.dart';
import 'package:ksub/domain/media/hongguo/hongguo_cloud_account_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_codec_capabilities.dart';
import 'package:ksub/domain/media/hongguo/hongguo_playback_routes.dart';
import 'package:ksub/domain/media/hongguo_resolver.dart';
import 'package:ksub/domain/media/video_cache_manager.dart';
import 'package:ksub/ui/hongguo/feed/hongguo_feed_screen.dart';
import 'package:ksub/ui/hongguo/hongguo_resolver_mode_selector.dart';
import 'package:ksub/ui/hongguo/hongguo_screen.dart';
import 'package:ksub/ui/hongguo/hongguo_settings_sheet.dart';
import 'package:ksub/ui/theme/app_theme.dart';

class _FakeDioAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _FakeDioAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HongguoPlaybackRoutes.instance.reset();
    HongguoCloudAccountService.instance.resetForTesting();
    HongguoFeedScreen.testOverrideEnablePlayer = false;
    await HongguoCodecCapabilities.instance.lessons.clearAll();
    HongguoCodecCapabilities.instance.setSupportForTesting(
      const HongguoCodecSupport(avcSupported: true, hevcSupported: true),
    );
  });

  tearDown(() {
    HongguoFeedScreen.testOverrideEnablePlayer = null;
    HongguoCodecCapabilities.instance.setSupportForTesting(null);
  });

  group('Hongguo HF+Local (/api/play_info) & HF modes', () {
    test(
      'resolveVideoInfoFromHfApi calls /api/play_info without downloading MP4',
      () async {
        var calledPlayInfo = false;
        var calledGradio = false;
        final dio = Dio();
        dio.httpClientAdapter = _FakeDioAdapter((options) async {
          if (options.uri.path == '/api/play_info') {
            calledPlayInfo = true;
            expect(options.method, 'GET');
            expect(options.uri.queryParameters['video_id'], '7703596571618708504');
            return ResponseBody.fromString(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'video_id': '7703596571618708504',
                'duration': 60,
                'real_main_url': 'https://v3-reading.qznovelvod.com/1080.mp4',
                'real_backup_url': 'https://v11-reading.qznovelvod.com/1080.mp4',
                'content_key': '073c4c5fdeb7916078748b8e501c6bb4',
                'quality': '1080p',
                'codec': 'hevc',
                'variants': [
                  {
                    'real_main_url': 'https://v3-reading.qznovelvod.com/1080.mp4',
                    'backup_url': 'https://v11-reading.qznovelvod.com/1080.mp4',
                    'content_key': '073c4c5fdeb7916078748b8e501c6bb4',
                    'quality': '1080p',
                    'definition': '1080p',
                    'codec': 'hevc',
                    'width': 1080,
                    'height': 1920,
                  },
                  {
                    'real_main_url': 'https://v3-reading.qznovelvod.com/720.mp4',
                    'backup_url': '',
                    'content_key': '073c4c5fdeb7916078748b8e501c6bb4',
                    'quality': '720p',
                    'definition': '720p',
                    'codec': 'h264',
                    'width': 720,
                    'height': 1280,
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            );
          }
          if (options.uri.path.contains('get_play_url')) {
            calledGradio = true;
          }
          return ResponseBody.fromString('not found', 404);
        });

        final resolver = HongguoResolver(dio: dio);
        final info = await resolver.resolveVideoInfoFromHfApi(
          '7703596571618708504',
          preferredQuality: '1080',
        );

        expect(calledPlayInfo, isTrue);
        expect(calledGradio, isFalse);
        expect(info.realMainUrl, 'https://v3-reading.qznovelvod.com/1080.mp4');
        expect(info.realBackupUrl, 'https://v11-reading.qznovelvod.com/1080.mp4');
        expect(info.contentKeyHex, '073c4c5fdeb7916078748b8e501c6bb4');
        expect(info.durationMs, 60000);
        expect(info.ladder?.renditions.length, 2);

        final h264Only = await resolver.resolveVideoInfoFromHfApi(
          '7703596571618708504',
          preferredQuality: '1080',
          forceH264: true,
        );
        expect(h264Only.realMainUrl, 'https://v3-reading.qznovelvod.com/720.mp4');
      },
    );

    test(
      'autoDeleteWatchedHongguoEpisodes cleans cached offline MP4 files > 3 eps back',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('hg_autodel_');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'),
              (call) async => tempDir.path,
            );
        addTearDown(() async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('plugins.flutter.io/path_provider'),
                null,
              );
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final cacheDir = await VideoCacheManager.getCacheDirectory();
        for (var ep = 1; ep <= 5; ep++) {
          final f = File('${cacheDir.path}${Platform.pathSeparator}hg_999001_ep$ep.mp4');
          await f.writeAsBytes(List<int>.filled(60000, ep));
        }

        final historyRepo = await HistoryRepository.getInstance();
        await historyRepo.autoDeleteWatchedHongguoEpisodes(
          seriesId: '999001',
          maxEpisodeIndex: 2,
          seriesTitle: 'Test',
        );

        expect(
          File('${cacheDir.path}${Platform.pathSeparator}hg_999001_ep1.mp4').existsSync(),
          isFalse,
        );
        expect(
          File('${cacheDir.path}${Platform.pathSeparator}hg_999001_ep2.mp4').existsSync(),
          isFalse,
        );
        expect(
          File('${cacheDir.path}${Platform.pathSeparator}hg_999001_ep3.mp4').existsSync(),
          isTrue,
        );
        expect(
          File('${cacheDir.path}${Platform.pathSeparator}hg_999001_ep5.mp4').existsSync(),
          isTrue,
        );
      },
    );
  });

  group('Hongguo 3-mode selector UI & Drama Detail -> Feed flow', () {
    testWidgets(
      'HongguoResolverModeSelector shows Local | HF+Local | HF and toggles ? help explanation',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        var currentMode = 'local';

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: StatefulBuilder(
                builder: (ctx, setState) => HongguoResolverModeSelector(
                  value: currentMode,
                  onChanged: (next) => setState(() => currentMode = next),
                ),
              ),
            ),
          ),
        );

        expect(find.text('Local'), findsNWidgets(2)); // header indicator + pill
        expect(find.text('HF+Local'), findsOneWidget);
        expect(find.text('HF'), findsOneWidget);

        // Help explanation starts collapsed.
        final crossFadeBefore = tester.widget<AnimatedCrossFade>(
          find.byType(AnimatedCrossFade),
        );
        expect(crossFadeBefore.crossFadeState, CrossFadeState.showFirst);

        // Tap `?` icon -> reveals explanation.
        await tester.tap(find.byKey(const Key('hongguo_resolver_mode_help_btn')));
        await tester.pumpAndSettle();
        final crossFadeAfter = tester.widget<AnimatedCrossFade>(
          find.byType(AnimatedCrossFade),
        );
        expect(crossFadeAfter.crossFadeState, CrossFadeState.showSecond);

        // Tap `HF+Local` -> updates selected mode.
        await tester.tap(find.byKey(const Key('hongguo_resolver_mode_hf_local')));
        await tester.pumpAndSettle();
        expect(currentMode, 'hf_local');

        // Tap `HF` -> updates selected mode.
        await tester.tap(find.byKey(const Key('hongguo_resolver_mode_hf')));
        await tester.pumpAndSettle();
        expect(currentMode, 'hf');

        // Tap `?` again -> collapses explanation.
        await tester.tap(find.byKey(const Key('hongguo_resolver_mode_help_btn')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<AnimatedCrossFade>(find.byType(AnimatedCrossFade)).crossFadeState,
          CrossFadeState.showFirst,
        );
      },
    );

    testWidgets(
      'HongguoSettingsSheet persists selected 3-mode engine',
      (tester) async {
        tester.view.physicalSize = const Size(760, 1024);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: const Scaffold(body: HongguoSettingsSheet()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Local'), findsWidgets);
        expect(find.text('HF+Local'), findsOneWidget);
        expect(find.text('HF'), findsOneWidget);

        await tester.tap(find.byKey(const Key('hongguo_resolver_mode_hf_local')));
        await tester.pumpAndSettle();

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('hongguo_video_resolver_engine'), 'hf_local');
      },
    );

    testWidgets(
      'Drama detail sheet removes swipe button and Vietsub/Lồng Tiếng open HongguoFeedScreen directly',
      (tester) async {
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const detail = HongguoDramaDetail(
          seriesId: '7687919221593885758',
          title: 'Vạn Yêu Đồ Lục',
          cover: '',
          intro: 'Mô tả phim',
          totalEpisodes: 5,
          episodes: [
            HongguoEpisodeItem(index: 1, vid: 'v1', title: 'Tập 1', isAccessible: true),
            HongguoEpisodeItem(index: 2, vid: 'v2', title: 'Tập 2', isAccessible: true),
          ],
        );

        Future<void> openSheet(WidgetTester tester) async {
          await tester.pumpWidget(
            MaterialApp(
              key: UniqueKey(),
              theme: buildAppTheme(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showModalBottomSheet<void>(
                          context: ctx,
                          isScrollControlled: true,
                          builder: (_) => buildHongguoEpisodeSelectorSheetForTesting(
                            detail: detail,
                            resolver: HongguoResolver(),
                          ),
                        );
                      },
                      child: const Text('Open Sheet'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Sheet'));
          await tester.pumpAndSettle();

          // Swipe icon button beside Vietsub is gone.
          expect(find.byTooltip('Lướt xem thử dạng Shorts'), findsNothing);
          expect(find.byIcon(Icons.swipe_vertical_rounded), findsNothing);
          expect(find.text('Vietsub Tập 1'), findsOneWidget);
          expect(find.text('Lồng Tiếng Tập 1'), findsOneWidget);
        }

        await openSheet(tester);
        await tester.tap(find.text('Vietsub Tập 1'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 150));
        }

        final feedVietsub = tester.widget<HongguoFeedScreen>(
          find.byType(HongguoFeedScreen),
        );
        expect(
          feedVietsub.initialTranslationAction,
          HongguoFeedInitialAction.vietsub,
        );
        expect(feedVietsub.initialEpisodeIndex, 1);

        // Now verify Lồng Tiếng button opens Feed with dubbing action.
        await openSheet(tester);
        await tester.tap(find.text('Lồng Tiếng Tập 1'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 150));
        }

        final feedDubbing = tester.widget<HongguoFeedScreen>(
          find.byType(HongguoFeedScreen),
        );
        expect(
          feedDubbing.initialTranslationAction,
          HongguoFeedInitialAction.dubbing,
        );
      },
    );
  });
}
