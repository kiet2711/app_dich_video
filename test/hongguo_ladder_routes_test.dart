import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ksub/domain/media/hongguo/hongguo_codec_capabilities.dart';
import 'package:ksub/domain/media/hongguo/hongguo_device_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_local_engine.dart';
import 'package:ksub/domain/media/hongguo/hongguo_playback_routes.dart';
import 'package:ksub/domain/media/hongguo_resolver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HongguoPlaybackRoutes.instance.reset();
    HongguoLocalEngine.setDioForTesting(null);
    HongguoDeviceService.instance.resetForTesting();
    await HongguoCodecCapabilities.instance.lessons.clearAll();
    HongguoCodecCapabilities.instance.setSupportForTesting(
      const HongguoCodecSupport(avcSupported: true, hevcSupported: true),
    );
  });

  tearDown(() {
    HongguoLocalEngine.setDioForTesting(null);
    HongguoCodecCapabilities.instance.setSupportForTesting(null);
  });

  group('HongguoPlaybackRoutes', () {
    test('puts healthy hosts before cooled hosts and tracks recovery', () {
      const mainUrl = 'https://cdn-a.example.com/v1.mp4';
      const backupUrl = 'https://cdn-b.example.com/v1.mp4';

      expect(
        HongguoPlaybackRoutes.instance.orderUrls(<String>[mainUrl, backupUrl]),
        <String>[mainUrl, backupUrl],
      );

      HongguoPlaybackRoutes.instance.markFailed(mainUrl);
      expect(
        HongguoPlaybackRoutes.instance.orderUrls(<String>[mainUrl, backupUrl]),
        <String>[backupUrl, mainUrl],
      );

      HongguoPlaybackRoutes.instance.markHealthy(mainUrl);
      expect(
        HongguoPlaybackRoutes.instance.orderUrls(<String>[mainUrl, backupUrl]),
        <String>[mainUrl, backupUrl],
      );
    });
  });

  group('HongguoStreamLadder & DecoderLessons', () {
    final ladder = HongguoStreamLadder(
      durationMs: 118000,
      renditions: const <HongguoRendition>[
        HongguoRendition(
          vid: 'v1',
          definition: '1080p',
          codec: 'bytevc2',
          mainUrl: 'https://cdn.example.com/1080_bvc2.mp4',
          height: 1920,
          width: 1080,
          bitrate: 2000000,
        ),
        HongguoRendition(
          vid: 'v1',
          definition: '1080p',
          codec: 'bytevc1',
          mainUrl: 'https://cdn.example.com/1080_hevc.mp4',
          height: 1920,
          width: 1080,
          bitrate: 1500000,
        ),
        HongguoRendition(
          vid: 'v1',
          definition: '1080p',
          codec: 'h264',
          mainUrl: 'https://cdn.example.com/1080_h264.mp4',
          height: 1920,
          width: 1080,
          bitrate: 1800000,
        ),
        HongguoRendition(
          vid: 'v1',
          definition: '720p',
          codec: 'h264',
          mainUrl: 'https://cdn.example.com/720_h264.mp4',
          height: 1280,
          width: 720,
          bitrate: 1100000,
        ),
        HongguoRendition(
          vid: 'v1',
          definition: '480p',
          codec: 'h264',
          mainUrl: 'https://cdn.example.com/480_h264.mp4',
          height: 854,
          width: 480,
          bitrate: 600000,
        ),
      ],
    );

    test('filters out bytevc2 and picks requested tier', () {
      expect(ladder.availableQualityTiers, <String>['1080', '720', '480']);

      final best720 = ladder.selectBest(preferredQuality: '720');
      expect(best720?.qualityTier, 720);
      expect(best720?.normalizedCodec, 'h264');

      // HEVC supported -> picks bytevc1 1080p, NOT bytevc2!
      final best1080 = ladder.selectBest(preferredQuality: '1080');
      expect(best1080?.normalizedCodec, 'bytevc1');
      expect(best1080?.qualityTier, 1080);

      // When HEVC is unsupported, prefers H.264 1080p.
      final bestNoHevc = ladder.selectBest(
        preferredQuality: '1080',
        hardwareSupport: const HongguoCodecSupport(
          avcSupported: true,
          hevcSupported: false,
        ),
      );
      expect(bestNoHevc?.normalizedCodec, 'h264');
      expect(bestNoHevc?.qualityTier, 1080);
    });

    test('selectDowngrade steps HEVC -> H.264 at same tier before dropping resolution', () async {
      final first = ladder.selectBest(preferredQuality: '1080')!;
      expect(first.normalizedCodec, 'bytevc1');

      final second = ladder.selectDowngrade(first)!;
      expect(second.normalizedCodec, 'h264');
      expect(second.qualityTier, 1080);

      final third = ladder.selectDowngrade(
        second,
        excludedKeys: <String>{first.uniqueKey},
      )!;
      expect(third.normalizedCodec, 'h264');
      expect(third.qualityTier, 720);

      // Persist lesson and verify next selectBest skips blocked (bytevc1, 1080).
      final lessons = HongguoCodecCapabilities.instance.lessons;
      await lessons.learnFailure(first.normalizedCodec, first.qualityTier);
      expect(lessons.isBlocked('bytevc1', 1080), isTrue);

      final afterLesson = ladder.selectBest(
        preferredQuality: '1080',
        lessons: lessons,
      );
      expect(afterLesson?.normalizedCodec, 'h264');
    });
  });

  group('HongguoLocalEngine v5 resolution & duration normalization', () {
    test('normalizes seconds vs milliseconds correctly', () async {
      expect(HongguoLocalEngine.normalizeDurationMs(95), 95000);
      expect(HongguoLocalEngine.normalizeDurationMs('132.5'), 132500);
      expect(HongguoLocalEngine.normalizeDurationMs(125000), 125000);
      expect(HongguoLocalEngine.normalizeDurationMs(0), 0);

      final probed = await HongguoLocalEngine.resolveEffectiveDurationMs(
        localFilePath: '${Directory.systemTemp.path}/nonexistent_file.mp4',
        apiDurationRaw: 88,
        probeAudioFn: (_) async => 0,
      );
      expect(probed, 88000);
    });

    test('falls back from v5 failure to v3 and builds complete StreamLadder', () async {
      // Mock registered device so no live device_register call is made.
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      var sawV5 = false;
      var sawV3 = false;
      final apiDio = Dio();
      apiDio.httpClientAdapter = _FakeAdapter((options) async {
        final path = options.uri.path;
        if (path.contains('/player/v1') ||
            path.contains('/preload/v1') ||
            path.contains('/video_tab/')) {
          sawV5 = true;
          return ResponseBody.fromString('{"code":100103}', 200);
        }
        sawV3 = true;
        final model = <String, dynamic>{
          'video_duration': 104,
          'video_list': <String, dynamic>{
            'video_1': <String, dynamic>{
              'definition': '720p',
              'codec_type': 'h264',
              'main_url': base64Encode(utf8.encode('https://cdn.example.com/720.mp4')),
              'backup_url_1': base64Encode(utf8.encode('https://cdn-b.example.com/720.mp4')),
              'spade_a': '',
              'vwidth': 720,
              'vheight': 1280,
              'bitrate': 900000,
            },
            'video_2': <String, dynamic>{
              'definition': '1080p',
              'codec_type': 'bytevc1',
              'main_url': base64Encode(utf8.encode('https://cdn.example.com/1080.mp4')),
              'spade_a': '',
              'vwidth': 1080,
              'vheight': 1920,
              'bitrate': 1600000,
            },
          },
        };
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              '1004': <String, dynamic>{
                '987654321': <String, dynamic>{'video_model': model},
              },
            },
          }),
          200,
        );
      });
      HongguoLocalEngine.setDioForTesting(apiDio);

      final info = await HongguoLocalEngine.resolveVideoInfo(
        '987654321',
        preferredQuality: '720',
      );
      expect(sawV5, isTrue);
      expect(sawV3, isTrue);
      expect(info.durationMs, 104000);
      expect(info.realMainUrl, 'https://cdn.example.com/720.mp4');
      expect(info.ladder?.availableQualityTiers, <String>['1080', '720']);
      expect(HongguoLocalEngine.getCachedDurationMs('987654321'), 104000);
    });

    test('parses v5 list renditions with nested video_meta and selects 1080p over 360p', () async {
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      final apiDio = Dio();
      apiDio.httpClientAdapter = _FakeAdapter((options) async {
        final model = <String, dynamic>{
          'video_duration': 178.8,
          'video_list': <Map<String, dynamic>>[
            <String, dynamic>{
              'main_url': 'https://cdn.example.com/360.mp4',
              'backup_url': 'https://cdn-b.example.com/360.mp4',
              'video_meta': <String, dynamic>{
                'definition': '360p',
                'vtype': 'mp4',
                'vwidth': 360,
                'vheight': 640,
                'bitrate': 185604,
                'codec_type': 'bytevc1',
                'size': 4246436,
                'fps': 25,
              },
            },
            <String, dynamic>{
              'main_url': 'https://cdn.example.com/480.mp4',
              'video_meta': <String, dynamic>{
                'definition': '480p',
                'vtype': 'mp4',
                'vwidth': 480,
                'vheight': 854,
                'bitrate': 254713,
                'codec_type': 'bytevc1',
              },
            },
            <String, dynamic>{
              'main_url': 'https://cdn.example.com/720.mp4',
              'video_meta': <String, dynamic>{
                'definition': '720p',
                'vtype': 'mp4',
                'vwidth': 720,
                'vheight': 1280,
                'bitrate': 322842,
                'codec_type': 'bytevc1',
              },
            },
            <String, dynamic>{
              'main_url': 'https://cdn.example.com/1080.mp4',
              'video_meta': <String, dynamic>{
                'definition': '1080p',
                'vtype': 'mp4',
                'vwidth': 1080,
                'vheight': 1920,
                'bitrate': 576221,
                'codec_type': 'bytevc1',
              },
            },
          ],
        };
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              '1004': <String, dynamic>{
                '7699685725448457241': <String, dynamic>{'video_model': model},
              },
            },
          }),
          200,
        );
      });
      HongguoLocalEngine.setDioForTesting(apiDio);

      final infoAuto = await HongguoLocalEngine.resolveVideoInfo(
        '7699685725448457241',
        preferredQuality: 'auto',
      );
      expect(
        infoAuto.ladder?.availableQualityTiers,
        <String>['1080', '720', '480', '360'],
      );
      expect(infoAuto.selectedRendition?.qualityTier, 1080);
      expect(infoAuto.selectedRendition?.normalizedCodec, 'bytevc1');
      expect(infoAuto.selectedRendition?.width, 1080);
      expect(infoAuto.selectedRendition?.height, 1920);
      expect(infoAuto.realMainUrl, 'https://cdn.example.com/1080.mp4');
    });

    test('v3 fallback sends v3DeviceDefaults query params and prioritizes working hosts', () async {
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      Uri? v3Uri;
      final apiDio = Dio();
      apiDio.httpClientAdapter = _FakeAdapter((options) async {
        final path = options.uri.path;
        if (path.contains('/player/v1') ||
            path.contains('/preload/v1') ||
            path.contains('/video_tab/')) {
          return ResponseBody.fromString('', 200);
        }
        v3Uri = options.uri;
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              '11223344': <String, dynamic>{
                'video_model': <String, dynamic>{
                  'video_duration': 90,
                  'video_list': <String, dynamic>{
                    'video_1': <String, dynamic>{
                      'definition': '720p',
                      'codec_type': 'h264',
                      'main_url': 'https://cdn.example.com/v3_720.mp4',
                    },
                  },
                },
              },
            },
          }),
          200,
        );
      });
      HongguoLocalEngine.setDioForTesting(apiDio);

      final info = await HongguoLocalEngine.resolveVideoInfo('11223344');
      expect(info.realMainUrl, 'https://cdn.example.com/v3_720.mp4');
      expect(v3Uri?.host, 'api5-normal-hl.fqnovel.com');
      expect(v3Uri?.queryParameters['aid'], '8662');
      expect(v3Uri?.queryParameters['version_code'], '71332');
    });

    test('getDramaDetail recovers all episodes from mobile directory when web vid_list uses v1_ tokens', () async {
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      const seriesId = '7710503618658454553';
      const ep1WebToken = 'v1_OrVn8y1MeMEceiaS9W_vEwgRLqA';
      final webHtml = '''
<!doctype html><html><head>
<script type="application/ld+json">{"@type":"VideoObject","@id":"https://hongguoduanju.com/player/$seriesId/$ep1WebToken","url":"https://hongguoduanju.com/player/$seriesId/$ep1WebToken","contentUrl":"https://hongguoduanju.com/video/public/$ep1WebToken/360p.mp4"}</script>
<script>window._ROUTER_DATA = ${jsonEncode(<String, dynamic>{
        'loaderData': <String, dynamic>{
          'player_(series_id)/page': <String, dynamic>{
            'isSuccess': true,
            'series_id': seriesId,
            'vid': ep1WebToken,
            'publicVideoSeo': <String, dynamic>{
              'available': true,
              'seriesId': seriesId,
              'itemId': ep1WebToken,
            },
            'seriesDetail': <String, dynamic>{
              'series_id': seriesId,
              'series_name': '温夜潮湿',
              'episode_cnt': 5,
              'accessible_episode_cnt': 3,
              'vid_list': <String>[ep1WebToken, 'v1_ep2', 'v1_ep3'],
            },
          },
        },
      })};</script>
</head><body></body></html>
''';

      final resolverDio = Dio();
      resolverDio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.path == '/player/$seriesId') {
          return ResponseBody.fromString(
            webHtml,
            200,
            headers: <String, List<String>>{
              Headers.contentTypeHeader: <String>['text/html; charset=utf-8'],
            },
          );
        }
        if (options.uri.path == HongguoLocalEngine.directoryAllItemsPath) {
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'message': 'SUCCESS',
              'data': <String, dynamic>{
                'book_info': <String, dynamic>{
                  'original_book_name': '温夜潮湿',
                  'chapter_number': '5',
                },
                'item_data_list': <Map<String, dynamic>>[
                  <String, dynamic>{'item_id': '7710505458045291545', 'title': '第1集'},
                  <String, dynamic>{'item_id': '7710505735989251097', 'title': '第2集'},
                  <String, dynamic>{'item_id': '7710505735989251098', 'title': '第3集'},
                  <String, dynamic>{'item_id': '7710505442983562265', 'title': '第4集'},
                  <String, dynamic>{'item_id': '7710505442983562266', 'title': '第5集'},
                ],
              },
            }),
            200,
          );
        }
        return ResponseBody.fromString('not found', 404);
      });

      final resolver = HongguoResolver(dio: resolverDio);
      final detail = await resolver.getDramaDetail(seriesId);
      expect(detail.title, '温夜潮湿');
      expect(detail.totalEpisodes, 5);
      expect(detail.episodes.length, 5);
      expect(detail.episodes[0].vid, '7710505458045291545');
      expect(detail.episodes[1].vid, '7710505735989251097');
      expect(detail.episodes[3].vid, '7710505442983562265');

      // Episode 1 still resolves public web MP4 despite numeric item_id vs web v1_ token.
      final ep1Url = await resolver.getPublicWebPlayUrl(
        seriesId,
        detail.episodes[0].vid,
        episodeIndex: 1,
      );
      expect(
        ep1Url,
        'https://hongguoduanju.com/video/public/$ep1WebToken/360p.mp4',
      );

      // Episode 2 skips web MP4 immediately.
      final ep2Url = await resolver.getPublicWebPlayUrl(
        seriesId,
        detail.episodes[1].vid,
        episodeIndex: 2,
      );
      expect(ep2Url, isNull);
    });

    test('falls back from empty preload/v1 to GET video_tab/multi_video_model/v1/', () async {
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      var sawPreload = false;
      var sawVideoTab = false;
      final apiDio = Dio();
      apiDio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.path.contains('/preload/v1')) {
          sawPreload = true;
          expect(options.method, 'POST');
          expect(options.uri.queryParameters['version_code'], '74532');
          return ResponseBody.fromString('', 200);
        }
        if (options.uri.path.contains('/video_tab/')) {
          sawVideoTab = true;
          expect(options.method, 'GET');
          expect(options.uri.queryParameters['video_id'], '7711540627023875097');
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'video_model_data': <String, dynamic>{
                  '7711540627023875097': <String, dynamic>{
                    'video_model': <String, dynamic>{
                      'video_duration': 85.02,
                      'video_list': <String, dynamic>{
                        'video_1': <String, dynamic>{
                          'definition': '1080p',
                          'codec_type': 'bytevc1',
                          'main_url': base64Encode(
                            utf8.encode('https://cdn.example.com/tab_1080.mp4'),
                          ),
                        },
                      },
                    },
                  },
                },
              },
            }),
            200,
          );
        }
        return ResponseBody.fromString('', 200);
      });
      HongguoLocalEngine.setDioForTesting(apiDio);

      final info = await HongguoLocalEngine.resolveVideoInfo('7711540627023875097');
      expect(sawPreload, isTrue);
      expect(sawVideoTab, isTrue);
      expect(info.realMainUrl, 'https://cdn.example.com/tab_1080.mp4');
      expect(info.durationMs, 85020);
    });

    test('falls back from empty preload/v1 and video_tab to 7.4.5.32 player/v1 with playerUaV5', () async {
      final devDio = Dio();
      devDio.httpClientAdapter = _FakeAdapter((options) async {
        expect(options.headers['User-Agent'], contains('74532'));
        return ResponseBody.fromString(
          jsonEncode(<String, dynamic>{
            'device_id_str': '7491111111111111111',
            'install_id_str': '7492222222222222222',
          }),
          200,
        );
      });
      HongguoDeviceService.instance.setDioForTesting(devDio);

      var sawPreload = false;
      var sawPlayerV5 = false;
      final apiDio = Dio();
      apiDio.httpClientAdapter = _FakeAdapter((options) async {
        if (options.uri.path.contains('/preload/v1')) {
          sawPreload = true;
          expect(options.headers['User-Agent'], contains('tt-ok/'));
          expect(options.headers['User-Agent'], isNot(startsWith('okhttp/')));
          return ResponseBody.fromString('', 200);
        }
        if (options.uri.path.contains('/video_tab/')) {
          return ResponseBody.fromString('', 200);
        }
        if (options.uri.path.contains('/player/v1')) {
          sawPlayerV5 = true;
          expect(options.uri.queryParameters['version_code'], '74532');
          expect(options.uri.queryParameters['device_type'], '25053RT47C');
          expect(options.headers['User-Agent'], contains('tt-ok/'));
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                '7703596571618708504': <String, dynamic>{
                  'video_model': <String, dynamic>{
                    'video_duration': 60.117,
                    'video_list': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'definition': '1080p',
                        'codec_type': 'bytevc1',
                        'main_url': base64Encode(
                          utf8.encode('https://cdn.example.com/player_1080.mp4'),
                        ),
                      },
                    ],
                  },
                },
              },
            }),
            200,
          );
        }
        return ResponseBody.fromString('', 200);
      });
      HongguoLocalEngine.setDioForTesting(apiDio);

      final info = await HongguoLocalEngine.resolveVideoInfo('7703596571618708504');
      expect(sawPreload, isTrue);
      expect(sawPlayerV5, isTrue);
      expect(info.realMainUrl, 'https://cdn.example.com/player_1080.mp4');
      expect(info.durationMs, 60117);
    });
  });
}

class _FakeAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) fn;

  _FakeAdapter(this.fn);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      fn(options);
}

