import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/api/capcut_voice_catalog_client.dart';
import 'package:ksub/data/model/voice_model.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/tts/voice_catalog_service.dart';
import 'package:ksub/ui/tts/voice_selector_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeVoiceCatalogClient extends CapCutVoiceCatalogClient {
  final List<VoiceItem> Function() handler;

  _FakeVoiceCatalogClient(this.handler);

  @override
  Future<List<VoiceItem>> fetchVietnameseVoices() async => handler();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    VoicePresets.clearDynamicVoicesForTest();
  });

  group('VoicePresets & CapCutVoiceCatalogClient', () {
    test('static list includes both legacy and newly fetched Sami voices', () {
      final types = VoicePresets.staticVietnameseVoices
          .map((v) => v.voiceType)
          .toSet();
      expect(VoicePresets.staticVietnameseVoices.length, greaterThanOrEqualTo(250));
      expect(types, contains('BV074_streaming_dsp'));
      expect(types, contains('ICL_uranus_vi_female_yuenan1'));
      expect(types, contains('ICL_uranus_vi_male_pingjing'));
      expect(types, contains('ICL_uranus_id_female_zixin'));
      expect(types, contains('ICL_uranus_vi_male_shenchendiyu'));
      expect(types, isNot(contains('vi-VN-NamMinhNeural')));
      expect(types, isNot(contains('XJ2fW4ybq7HouelYYGcL')));
    });

    test('normalizeSearchText strips Vietnamese diacritics and đ', () {
      expect(
        VoicePresets.normalizeSearchText('Chàng Trai Ôn Hòa - Đĩnh Đạc'),
        'chang trai on hoa - dinh dac',
      );
    });

    test('updateDynamicVoices merges brand-new voices while preserving curated static names', () {
      final beforeRev = VoicePresets.voicesRevision.value;
      VoicePresets.updateDynamicVoices([
        const VoiceItem(
          voiceType: 'BV421_vivn_streaming',
          displayName: 'Nguồn nhỏ ngọt ngào',
          resourceId: '7252594014782755330',
        ),
        const VoiceItem(
          voiceType: 'ICL_uranus_vi_future_test',
          displayName: 'Giọng Tương Lai',
          resourceId: '9999999999999999999',
          gender: 'female',
        ),
      ]);

      expect(VoicePresets.voicesRevision.value, greaterThan(beforeRev));
      expect(VoicePresets.newlyDiscoveredCount, 1);

      final futureVoice = VoicePresets.findByVoiceType('ICL_uranus_vi_future_test');
      expect(futureVoice.displayName, 'Giọng Tương Lai');
      expect(futureVoice.isDynamic, isTrue);
      expect(VoicePresets.vietnameseVoices.first.voiceType, 'ICL_uranus_vi_future_test');

      final existing = VoicePresets.findByVoiceType('BV421_vivn_streaming');
      expect(existing.displayName, 'Nhỏ Ngọt Ngào');
    });

    test('parseVoicesFromPanelResponse keeps Sami Vietnamese voices and filters 11labs/microsoft', () {
      final raw = <String, dynamic>{
        'ret': '0',
        'data': {
          'category_resources': {
            '23648': {
              'effect_item_list': [
                {
                  'common_attr': {
                    'effect_id': '111',
                    'third_resource_id_str': '111',
                    'effect_type': 11,
                    'title': 'Giọng Sami Mới',
                    'category_ids': [23648, 33074],
                    'extra': jsonEncode({
                      'tonetype': {'voice_type': 'ICL_uranus_vi_male_sample'},
                    }),
                  },
                },
                {
                  'common_attr': {
                    'effect_id': '222',
                    'third_resource_id_str': '222',
                    'effect_type': 11,
                    'title': '11Labs VIP',
                    'category_ids': [23648],
                    'extra': jsonEncode({
                      'tonetype': {
                        'voice_type': 'XJ2fW4ybq7HouelYYGcL',
                        'platform': '11labs',
                      },
                    }),
                  },
                },
                {
                  'common_attr': {
                    'effect_id': '333',
                    'third_resource_id_str': '333',
                    'effect_type': 11,
                    'title': 'NamMin',
                    'category_ids': [23648],
                    'extra': jsonEncode({
                      'tonetype': {
                        'voice_type': 'vi-VN-NamMinhNeural',
                        'platform': 'microsoft',
                      },
                    }),
                  },
                },
                {
                  'common_attr': {
                    'effect_id': '444',
                    'third_resource_id_str': '444',
                    'effect_type': 9,
                    'title': 'Voice Effect Not TTS',
                    'category_ids': [23648],
                    'extra': jsonEncode({
                      'tonetype': {'voice_type': 'should_skip'},
                    }),
                  },
                },
              ],
            },
            '30313': {
              'effect_item_list': [
                {
                  'common_attr': {
                    'effect_id': '555',
                    'third_resource_id_str': '555',
                    'effect_type': 11,
                    'title': 'Thuần Việt Ngoài Tab',
                    'category_ids': [30313, 33087],
                    'extra': jsonEncode({
                      'tonetype': {'voice_type': 'ICL_uranus_vi_female_extra'},
                    }),
                  },
                },
                {
                  'common_attr': {
                    'effect_id': '666',
                    'third_resource_id_str': '666',
                    'effect_type': 11,
                    'title': 'English Only',
                    'category_ids': [30313],
                    'extra': jsonEncode({
                      'tonetype': {'voice_type': 'ICL_en_female_test'},
                    }),
                  },
                },
              ],
            },
          },
        },
      };

      final parsed = CapCutVoiceCatalogClient.parseVoicesFromPanelResponse(raw);
      expect(parsed.map((v) => v.voiceType).toList(), [
        'ICL_uranus_vi_male_sample',
        'ICL_uranus_vi_female_extra',
      ]);
      expect(parsed[0].gender, 'male');
      expect(parsed[1].gender, 'female');
    });

    test('VoiceCatalogService persists fetched voices and loads from cache', () async {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (MethodCall call) async => null,
          );
      final settings = await SettingsRepository.getInstance();
      final service = VoiceCatalogService(
        client: _FakeVoiceCatalogClient(
          () => const [
            VoiceItem(
              voiceType: 'ICL_uranus_vi_dynamic_cached',
              displayName: 'Giọng Cache Mới',
              resourceId: '8888888888888888888',
              gender: 'female',
            ),
          ],
        ),
      );

      final result = await service.refreshVoices(settings: settings, force: true);
      expect(result.success, isTrue);
      expect(result.newlyAddedCount, 1);
      expect(settings.cachedCapcutVoicesJson, contains('ICL_uranus_vi_dynamic_cached'));

      VoicePresets.clearDynamicVoicesForTest();
      expect(VoicePresets.newlyDiscoveredCount, 0);

      await service.loadCachedVoices(settings);
      expect(VoicePresets.newlyDiscoveredCount, 1);
      expect(
        VoicePresets.findByVoiceType('ICL_uranus_vi_dynamic_cached').displayName,
        'Giọng Cache Mới',
      );
    });
  });

  group('VoiceSelectorSheet search & filter UI', () {
    testWidgets('supports accent-insensitive search, Search button, and Clear button', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  VoiceSelectorSheet.show(
                    context,
                    currentVoiceType: VoicePresets.defaultVoice.voiceType,
                  );
                },
                child: const Text('Mở giọng'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Mở giọng'));
      await tester.pumpAndSettle();

      expect(find.text('Tìm'), findsOneWidget);
      expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
      expect(
        find.text('${VoicePresets.vietnameseVoices.length} giọng đọc CapCut tiếng Việt'),
        findsOneWidget,
      );

      // Search without Vietnamese diacritics
      await tester.enterText(find.byType(TextField).first, 'on hoa');
      await tester.pump();
      await tester.tap(find.text('Tìm'));
      await tester.pump();

      expect(find.text('Chàng Trai Ôn Hòa'), findsOneWidget);
      expect(find.text('Chị Dịu Dàng'), findsNothing);

      // Clear button empties TextField and restores list
      await tester.tap(find.byTooltip('Xóa tìm kiếm'));
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField).first);
      expect(textField.controller?.text, isEmpty);
      expect(find.text('Chị Dịu Dàng'), findsOneWidget);
    });
  });
}
