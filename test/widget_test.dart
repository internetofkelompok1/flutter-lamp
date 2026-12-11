import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iot_flutter/main.dart';
import 'package:iot_flutter/models/lamp_status.dart';
import 'package:iot_flutter/services/network_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('LampControlApp renders mode selector and 3 lamps', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const LampControlApp());
    await tester.pump();

    expect(find.text('ESP32 Lamp Control'), findsOneWidget);
    expect(find.text('Network (Wi-Fi)'), findsOneWidget);
    expect(find.text('Bluetooth (BLE)'), findsOneWidget);
    expect(find.text('Lamp 1'), findsOneWidget);
    expect(find.text('Lamp 2'), findsOneWidget);
    expect(find.text('Lamp 3'), findsOneWidget);
    expect(find.text('Gemini'), findsOneWidget);
  });

  test('LampStatus.fromJson parses ESP32 payload correctly', () {
    final status = LampStatus.fromJson({
      'l1': 1,
      'l2': 0,
      'l3': 1,
      'wifi': 1,
      'ip': '192.168.1.42',
      'mqtt': 1,
      'rssi': -58,
    });

    expect(status.lamps, [true, false, true]);
    expect(status.wifiConnected, true);
    expect(status.ipAddress, '192.168.1.42');
    expect(status.mqttConnected, true);
    expect(status.rssi, -58);
  });

  test('NetworkService sends relay command and parses response', () async {
    final mockClient = MockClient((request) async {
      expect(request.url.path, '/relay');
      expect(request.url.queryParameters['id'], '2');
      expect(request.url.queryParameters['state'], '1');
      return http.Response(
        jsonEncode({
          'l1': 0,
          'l2': 1,
          'l3': 0,
          'wifi': 1,
          'ip': '192.168.1.42',
          'mqtt': 1,
          'rssi': -55,
        }),
        200,
      );
    });

    final service = NetworkService(client: mockClient);
    final status = await service.setLamp('http://192.168.1.42/', 2, true);

    expect(status.lamps, [false, true, false]);
    expect(status.ipAddress, '192.168.1.42');
  });
}
