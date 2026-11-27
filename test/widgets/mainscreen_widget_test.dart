import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iboard_app/http/api_client.dart';
import 'package:iboard_app/managers/file_manager.dart';
import 'package:iboard_app/providers/announcement_provider.dart';
import 'package:iboard_app/providers/app_data_provider.dart';
import 'package:iboard_app/providers/arrear_provider.dart';
import 'package:iboard_app/widgets/mainscreen/main_display/mainscreen_widget.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('shows arrears on unit selection and updates on fee changes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 1920));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({
      'management_fee_cache': _feeCache([
        {'2026-06': -120},
      ], [
        {'2026-06': -180},
      ]),
      'other_fee_cache': _feeCache([
        {'trs_to': '2026-05', 'trs_val': 50, 'item_id': 'Lift maintenance'},
      ], []),
    });

    const baseUrl = 'http://example.test';
    final api = ApiClient(baseUrl: baseUrl);
    final appData = AppDataProvider(baseUrl: baseUrl);
    final announcements = AnnouncementProvider(api, appData, FileManager());
    final arrears = ArrearProvider(apiClient: api, appDataProvider: appData);
    addTearDown(appData.dispose);
    addTearDown(announcements.dispose);
    addTearDown(arrears.dispose);
    await arrears.loadFromCache();

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: announcements),
        ChangeNotifierProvider.value(value: arrears),
      ],
      child: const MaterialApp(home: Scaffold(body: MainScreenWidget())),
    ));

    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('欠費查詢');
    await tap('01');
    expect(find.text('-120'), findsNothing);

    await tap('A');
    expect(find.text('-120'), findsOneWidget);
    expect(find.text('查詢繳費記錄'), findsNothing);
    expect(find.text('Query Payment Records'), findsNothing);

    await tap('其他費用');
    expect(find.text('-120'), findsNothing);
    expect(find.text('Lift maintenance'), findsOneWidget);

    await tap('02');
    expect(find.text('Lift maintenance'), findsNothing);
    expect(find.text('暫無其他費用數據'), findsNothing);

    await tap('A');
    expect(find.text('暫無其他費用數據'), findsOneWidget);

    await tap('管理費用');
    expect(find.text('-180'), findsOneWidget);
    expect(find.text('暫無其他費用數據'), findsNothing);
  });
}

String _feeCache(List<Map<String, Object>> firstFloorBills,
    List<Map<String, Object>> secondFloorBills) {
  return jsonEncode({
    'blocks': [
      {
        'name': '',
        'floors': [
          {
            'name': '01',
            'units': [
              {'name': 'A', 'bills': firstFloorBills},
            ],
          },
          {
            'name': '02',
            'units': [
              {'name': 'A', 'bills': secondFloorBills},
            ],
          },
        ],
      },
    ],
  });
}
