import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/lamp_status.dart';

class BleService {
  static const String targetDeviceName = 'ESP32-Lamp-Control';
  static final Guid serviceUuid = Guid('4fafc201-1fb5-459e-8fcc-c5c9c331914b');
  static final Guid cmdCharUuid = Guid('beb5483e-36e1-4688-b7f5-ea07361b26a8');
  static final Guid statCharUuid = Guid('cba1d466-344c-4be3-ab3f-189f80dd7518');

  BluetoothDevice? _device;
  BluetoothCharacteristic? _cmdChar;
  BluetoothCharacteristic? _statChar;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _connSub;

  final StreamController<LampStatus> _statusController =
      StreamController<LampStatus>.broadcast();
  final StreamController<bool> _connectionController =
      StreamController<bool>.broadcast();

  Stream<LampStatus> get statusStream => _statusController.stream;
  Stream<bool> get connectionStream => _connectionController.stream;

  bool get isConnected => _device != null && _cmdChar != null;
  String? get connectedDeviceName => _device?.platformName;

  Future<bool> ensurePermissions() async {
    if (kIsWeb || !Platform.isAndroid) return true;

    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();

    final scanOk = statuses[Permission.bluetoothScan]?.isGranted ?? false;
    final connOk = statuses[Permission.bluetoothConnect]?.isGranted ?? false;
    final locOk = statuses[Permission.locationWhenInUse]?.isGranted ?? false;

    return (scanOk && connOk) || locOk;
  }

  Future<List<ScanResult>> scanDevices({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final granted = await ensurePermissions();
    if (!granted) {
      throw Exception('Bluetooth permission denied.');
    }

    final adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      if (!kIsWeb && Platform.isAndroid) {
        await FlutterBluePlus.turnOn();
      } else {
        throw Exception('Please turn on Bluetooth.');
      }
    }

    final Map<String, ScanResult> resultsById = {};
    final sub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        resultsById[r.device.remoteId.str] = r;
      }
    });

    await FlutterBluePlus.startScan(timeout: timeout);
    await Future.delayed(timeout);
    await FlutterBluePlus.stopScan();
    await sub.cancel();

    final list = resultsById.values.toList();
    list.sort((a, b) {
      final aMatch = a.device.platformName == targetDeviceName ||
          a.advertisementData.serviceUuids.contains(serviceUuid);
      final bMatch = b.device.platformName == targetDeviceName ||
          b.advertisementData.serviceUuids.contains(serviceUuid);
      if (aMatch != bMatch) return aMatch ? -1 : 1;
      return b.rssi.compareTo(a.rssi);
    });
    return list;
  }

  Future<void> connect(BluetoothDevice device) async {
    await disconnect();

    await device.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 10),
    );
    _device = device;

    _connSub = device.connectionState.listen((state) {
      final connected = state == BluetoothConnectionState.connected;
      _connectionController.add(connected);
      if (!connected) {
        _cleanupChars();
      }
    });

    final services = await device.discoverServices();
    for (final s in services) {
      if (s.uuid == serviceUuid) {
        for (final c in s.characteristics) {
          if (c.uuid == cmdCharUuid) {
            _cmdChar = c;
          } else if (c.uuid == statCharUuid) {
            _statChar = c;
          }
        }
      }
    }

    if (_cmdChar == null || _statChar == null) {
      await disconnect();
      throw Exception('ESP32 Lamp BLE service not found on this device.');
    }

    await _statChar!.setNotifyValue(true);
    _notifySub = _statChar!.onValueReceived.listen(_handleRawStatus);

    final initialBytes = await _statChar!.read();
    _handleRawStatus(initialBytes);
    _connectionController.add(true);
  }

  void _handleRawStatus(List<int> bytes) {
    if (bytes.isEmpty) return;
    try {
      final raw = utf8.decode(bytes);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        _statusController.add(LampStatus.fromJson(decoded));
      }
    } catch (_) {
      // Ignore malformed notification frames
    }
  }

  Future<void> sendCommand(String command) async {
    final cmdChar = _cmdChar;
    if (cmdChar == null) {
      throw Exception('Not connected via Bluetooth.');
    }
    await cmdChar.write(
      utf8.encode(command),
      withoutResponse: cmdChar.properties.writeWithoutResponse,
    );
  }

  Future<void> setLamp(int id, bool state) {
    return sendCommand('$id:${state ? 1 : 0}');
  }

  Future<void> setAll(bool state) {
    return sendCommand('ALL:${state ? 1 : 0}');
  }

  Future<void> requestStatus() {
    return sendCommand('STATUS');
  }

  void _cleanupChars() {
    _notifySub?.cancel();
    _notifySub = null;
    _cmdChar = null;
    _statChar = null;
  }

  void _emitConnection(bool connected) {
    if (!_connectionController.isClosed) {
      _connectionController.add(connected);
    }
  }

  Future<void> disconnect() async {
    _cleanupChars();
    await _connSub?.cancel();
    _connSub = null;
    final dev = _device;
    _device = null;
    if (dev != null) {
      try {
        await dev.disconnect();
      } catch (_) {}
    }
    _emitConnection(false);
  }

  Future<void> dispose() async {
    await disconnect();
    await _statusController.close();
    await _connectionController.close();
  }
}
