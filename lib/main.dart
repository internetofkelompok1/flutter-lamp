import 'dart:async';
import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/lamp_status.dart';
import 'services/ble_service.dart';
import 'services/network_service.dart';

void main() {
  runApp(const LampControlApp());
}

enum ControlMode { network, bluetooth }

class LampControlApp extends StatelessWidget {
  const LampControlApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ESP32 Lamp Control',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFFB300),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const LampDashboardPage(),
    );
  }
}

class LampDashboardPage extends StatefulWidget {
  const LampDashboardPage({super.key});

  @override
  State<LampDashboardPage> createState() => _LampDashboardPageState();
}

class _LampDashboardPageState extends State<LampDashboardPage> {
  static const _prefHostKey = 'esp32_host';
  static const _prefModeKey = 'control_mode';
  static const _defaultHost = 'esp32-lamp.local';

  final BleService _bleService = BleService();
  final NetworkService _networkService = NetworkService();
  final TextEditingController _hostController = TextEditingController(
    text: _defaultHost,
  );

  ControlMode _mode = ControlMode.network;
  LampStatus _status = LampStatus.initial();

  bool _networkConnected = false;
  bool _bleConnected = false;
  bool _busy = false;
  bool _scanning = false;
  String? _errorMessage;

  Timer? _networkPollTimer;
  StreamSubscription<LampStatus>? _bleStatusSub;
  StreamSubscription<bool>? _bleConnSub;

  @override
  void initState() {
    super.initState();
    _initPrefsAndStreams();
  }

  Future<void> _initPrefsAndStreams() async {
    final prefs = await SharedPreferences.getInstance();
    final savedHost = prefs.getString(_prefHostKey);
    final savedMode = prefs.getString(_prefModeKey);

    if (savedHost != null && savedHost.isNotEmpty) {
      _hostController.text = savedHost;
    }
    if (savedMode == 'bluetooth') {
      _mode = ControlMode.bluetooth;
    }

    _bleStatusSub = _bleService.statusStream.listen((status) {
      if (!mounted) return;
      setState(() {
        _status = status;
        _errorMessage = null;
      });
      if (status.ipAddress.isNotEmpty &&
          _hostController.text == _defaultHost) {
        _hostController.text = status.ipAddress;
        _saveHost(status.ipAddress);
      }
    });

    _bleConnSub = _bleService.connectionStream.listen((connected) {
      if (!mounted) return;
      setState(() {
        _bleConnected = connected;
      });
    });

    if (mounted) {
      setState(() {});
      if (_mode == ControlMode.network) {
        _refreshNetworkStatus(silent: true);
      }
    }
  }

  Future<void> _saveHost(String host) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefHostKey, host.trim());
  }

  Future<void> _saveMode(ControlMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefModeKey,
      mode == ControlMode.bluetooth ? 'bluetooth' : 'network',
    );
  }

  bool get _isActiveConnected =>
      _mode == ControlMode.network ? _networkConnected : _bleConnected;

  void _switchMode(ControlMode newMode) {
    if (_mode == newMode) return;
    setState(() {
      _mode = newMode;
      _errorMessage = null;
    });
    _saveMode(newMode);

    if (newMode == ControlMode.network) {
      _refreshNetworkStatus(silent: true);
      _startNetworkPolling();
    } else {
      _stopNetworkPolling();
      if (_bleConnected) {
        _bleService.requestStatus().catchError((_) {});
      }
    }
  }

  void _startNetworkPolling() {
    _stopNetworkPolling();
    _networkPollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_mode == ControlMode.network && _networkConnected && !_busy) {
        _refreshNetworkStatus(silent: true);
      }
    });
  }

  void _stopNetworkPolling() {
    _networkPollTimer?.cancel();
    _networkPollTimer = null;
  }

  Future<void> _refreshNetworkStatus({bool silent = false}) async {
    final host = _hostController.text.trim();
    if (host.isEmpty) {
      setState(() => _errorMessage = 'Please enter ESP32 IP or hostname.');
      return;
    }

    if (!silent) {
      setState(() {
        _busy = true;
        _errorMessage = null;
      });
    }

    try {
      await _saveHost(host);
      final status = await _networkService.fetchStatus(host);
      if (!mounted) return;
      setState(() {
        _status = status;
        _networkConnected = true;
        _errorMessage = null;
      });
      _startNetworkPolling();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _networkConnected = false;
        if (!silent) {
          _errorMessage = 'Network error: ${e.toString().replaceFirst('Exception: ', '')}';
        }
      });
    } finally {
      if (mounted && !silent) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _scanAndPickBleDevice() async {
    setState(() {
      _scanning = true;
      _errorMessage = null;
    });

    try {
      final results = await _bleService.scanDevices();
      if (!mounted) return;
      setState(() => _scanning = false);

      if (results.isEmpty) {
        setState(() {
          _errorMessage = 'No Bluetooth devices found. Make sure ESP32 is powered on.';
        });
        return;
      }

      final selected = await showModalBottomSheet<BluetoothDevice>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => _BleDevicePickerSheet(results: results),
      );

      if (selected != null && mounted) {
        await _connectBleDevice(selected);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _connectBleDevice(BluetoothDevice device) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await _bleService.connect(device);
      if (!mounted) return;
      setState(() {
        _bleConnected = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _bleConnected = false;
        _errorMessage = 'BLE connection failed: ${e.toString().replaceFirst('Exception: ', '')}';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnectBle() async {
    setState(() => _busy = true);
    await _bleService.disconnect();
    if (!mounted) return;
    setState(() {
      _bleConnected = false;
      _busy = false;
    });
  }

  Future<void> _toggleLamp(int index, bool newState) async {
    final lampId = index + 1;
    setState(() {
      _busy = true;
      _errorMessage = null;
    });

    try {
      if (_mode == ControlMode.network) {
        final updated = await _networkService.setLamp(
          _hostController.text.trim(),
          lampId,
          newState,
        );
        if (!mounted) return;
        setState(() {
          _status = updated;
          _networkConnected = true;
        });
      } else {
        await _bleService.setLamp(lampId, newState);
        if (!mounted) return;
        final nextLamps = List<bool>.from(_status.lamps);
        nextLamps[index] = newState;
        setState(() {
          _status = _status.copyWith(lamps: nextLamps);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setAllLamps(bool newState) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });

    try {
      if (_mode == ControlMode.network) {
        final updated = await _networkService.setAll(
          _hostController.text.trim(),
          newState,
        );
        if (!mounted) return;
        setState(() {
          _status = updated;
          _networkConnected = true;
        });
      } else {
        await _bleService.setAll(newState);
        if (!mounted) return;
        setState(() {
          _status = _status.copyWith(lamps: [newState, newState, newState]);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openGemini() async {
    try {
      if (!kIsWeb && Platform.isAndroid) {
        // 1. Try opening the Gemini app directly by package
        try {
          const geminiIntent = AndroidIntent(
            action: 'android.intent.action.VIEW',
            data: 'https://gemini.google.com/app',
            package: 'com.google.android.apps.bard',
          );
          await geminiIntent.launch();
          return;
        } catch (_) {}

        // 2. Fallback to system ASSIST action (opens Gemini if set as default)
        try {
          const assistIntent = AndroidIntent(
            action: 'android.intent.action.ASSIST',
          );
          await assistIntent.launch();
          return;
        } catch (_) {}
      }

      // 3. Fallback to Gemini web URL (or App Link)
      final webUri = Uri.parse('https://gemini.google.com/app');
      final launched = await launchUrl(
        webUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        setState(() {
          _errorMessage = 'Could not open Gemini on this device.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'Failed to open Gemini: ${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  @override
  void dispose() {
    _stopNetworkPolling();
    _bleStatusSub?.cancel();
    _bleConnSub?.cancel();
    _bleService.dispose();
    _networkService.dispose();
    _hostController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final activeCount = _status.lamps.where((e) => e).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('ESP32 Lamp Control'),
        centerTitle: false,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Chip(
              avatar: Icon(
                _isActiveConnected ? Icons.check_circle : Icons.cloud_off,
                size: 16,
                color: _isActiveConnected ? Colors.greenAccent : colors.error,
              ),
              label: Text(
                _isActiveConnected ? 'Connected' : 'Disconnected',
                style: const TextStyle(fontSize: 12),
              ),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openGemini,
        icon: const Icon(Icons.auto_awesome),
        label: const Text('Gemini'),
        tooltip: 'Open Gemini for voice control',
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          children: [
            // Mode Switcher
            SegmentedButton<ControlMode>(
              segments: const [
                ButtonSegment(
                  value: ControlMode.network,
                  icon: Icon(Icons.wifi),
                  label: Text('Network (Wi-Fi)'),
                ),
                ButtonSegment(
                  value: ControlMode.bluetooth,
                  icon: Icon(Icons.bluetooth),
                  label: Text('Bluetooth (BLE)'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged: (sel) => _switchMode(sel.first),
            ),
            const SizedBox(height: 16),

            // Connection Card
            if (_mode == ControlMode.network)
              _buildNetworkCard(colors)
            else
              _buildBluetoothCard(colors),

            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline, color: colors.onErrorContainer),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(color: colors.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 20),

            // Master Controls Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Lamps ($activeCount/3 ON)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _isActiveConnected && !_busy
                          ? () => _setAllLamps(false)
                          : null,
                      icon: const Icon(Icons.power_off, size: 18),
                      label: const Text('All OFF'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _isActiveConnected && !_busy
                          ? () => _setAllLamps(true)
                          : null,
                      icon: const Icon(Icons.light_mode, size: 18),
                      label: const Text('All ON'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),

            // 3 Lamp Cards
            ...List.generate(3, (index) {
              const gpioPins = [4, 16, 17];
              final isOn = _status.lamps[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _LampCard(
                  title: 'Lamp ${index + 1}',
                  subtitle: 'Relay IN${index + 1} • GPIO ${gpioPins[index]}',
                  isOn: isOn,
                  enabled: _isActiveConnected && !_busy,
                  onChanged: (val) => _toggleLamp(index, val),
                ),
              );
            }),

            // Telemetry Footer
            if (_status.ipAddress.isNotEmpty || _status.mqttConnected)
              Card(
                elevation: 0,
                color: colors.surfaceContainerHighest.withValues(alpha: 0.4),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    children: [
                      _TelemetryChip(
                        icon: Icons.lan,
                        label: _status.ipAddress.isNotEmpty
                            ? 'IP: ${_status.ipAddress}'
                            : 'Wi-Fi: Offline',
                      ),
                      _TelemetryChip(
                        icon: Icons.cloud_done,
                        label: _status.mqttConnected
                            ? 'Adafruit IO: Online'
                            : 'Adafruit IO: Offline',
                      ),
                      if (_status.rssi != 0)
                        _TelemetryChip(
                          icon: Icons.network_wifi,
                          label: 'RSSI: ${_status.rssi} dBm',
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildNetworkCard(ColorScheme colors) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Local Network (HTTP)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 4),
            Text(
              'Connect to the same Wi-Fi as your ESP32 and enter its IP or esp32-lamp.local',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _hostController,
                    decoration: const InputDecoration(
                      labelText: 'ESP32 Host / IP',
                      hintText: '192.168.1.42 or esp32-lamp.local',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    keyboardType: TextInputType.url,
                    onSubmitted: (_) => _refreshNetworkStatus(),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : () => _refreshNetworkStatus(),
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync),
                  label: Text(_networkConnected ? 'Refresh' : 'Connect'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBluetoothCard(ColorScheme colors) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Bluetooth Low Energy (BLE)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 4),
            Text(
              _bleConnected
                  ? 'Connected to ${_bleService.connectedDeviceName ?? BleService.targetDeviceName}'
                  : 'Scan for "${BleService.targetDeviceName}" to control lamps without Wi-Fi.',
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (!_bleConnected)
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: (_scanning || _busy)
                          ? null
                          : _scanAndPickBleDevice,
                      icon: _scanning
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_searching),
                      label: Text(_scanning ? 'Scanning...' : 'Scan & Connect'),
                    ),
                  )
                else ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _disconnectBle,
                      icon: const Icon(Icons.bluetooth_disabled),
                      label: const Text('Disconnect'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _bleService.requestStatus().catchError((e) {
                              setState(() => _errorMessage = e.toString());
                            }),
                    icon: const Icon(Icons.sync),
                    label: const Text('Sync'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LampCard extends StatelessWidget {
  const _LampCard({
    required this.title,
    required this.subtitle,
    required this.isOn,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool isOn;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Card(
      elevation: isOn ? 4 : 1,
      color: isOn
          ? colors.primaryContainer.withValues(alpha: 0.35)
          : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isOn ? colors.primary : colors.outlineVariant.withValues(alpha: 0.4),
          width: isOn ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: enabled ? () => onChanged(!isOn) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isOn
                      ? Colors.amber.withValues(alpha: 0.25)
                      : colors.surfaceContainerHighest,
                ),
                child: Icon(
                  isOn ? Icons.lightbulb : Icons.lightbulb_outline,
                  color: isOn ? Colors.amberAccent : colors.onSurfaceVariant,
                  size: 28,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: isOn,
                onChanged: enabled ? onChanged : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TelemetryChip extends StatelessWidget {
  const _TelemetryChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}

class _BleDevicePickerSheet extends StatelessWidget {
  const _BleDevicePickerSheet({required this.results});

  final List<ScanResult> results;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.bluetooth),
                SizedBox(width: 8),
                Text(
                  'Select BLE Device',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: results.length,
              itemBuilder: (context, index) {
                final r = results[index];
                final name = r.device.platformName.isNotEmpty
                    ? r.device.platformName
                    : (r.advertisementData.advName.isNotEmpty
                        ? r.advertisementData.advName
                        : 'Unnamed Device');
                final isTarget = name == BleService.targetDeviceName ||
                    r.advertisementData.serviceUuids.any(
                      (u) =>
                          u.toString().toLowerCase() ==
                          BleService.serviceUuid.str.toLowerCase(),
                    );

                return ListTile(
                  leading: Icon(
                    isTarget ? Icons.lightbulb : Icons.bluetooth,
                    color: isTarget ? Colors.amberAccent : null,
                  ),
                  title: Text(
                    name,
                    style: TextStyle(
                      fontWeight: isTarget ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                  subtitle: Text('${r.device.remoteId.str} • ${r.rssi} dBm'),
                  trailing: isTarget
                      ? const Chip(
                          label: Text('ESP32', style: TextStyle(fontSize: 11)),
                          visualDensity: VisualDensity.compact,
                        )
                      : null,
                  onTap: () => Navigator.of(context).pop(r.device),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
