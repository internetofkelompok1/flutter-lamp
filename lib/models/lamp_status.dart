enum ControlMode { network, bluetooth }

class LampStatus {
  const LampStatus({
    required this.lamps,
    required this.wifiConnected,
    required this.ipAddress,
    required this.mqttConnected,
    required this.rssi,
  });

  factory LampStatus.initial() {
    return const LampStatus(
      lamps: [false, false, false],
      wifiConnected: false,
      ipAddress: '',
      mqttConnected: false,
      rssi: 0,
    );
  }

  factory LampStatus.fromJson(Map<String, dynamic> json) {
    bool parseBool(dynamic value) {
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        final v = value.toLowerCase();
        return v == '1' || v == 'true' || v == 'on';
      }
      return false;
    }

    return LampStatus(
      lamps: [
        parseBool(json['l1']),
        parseBool(json['l2']),
        parseBool(json['l3']),
      ],
      wifiConnected: parseBool(json['wifi']),
      ipAddress: (json['ip'] ?? '').toString(),
      mqttConnected: parseBool(json['mqtt']),
      rssi: (json['rssi'] is num) ? (json['rssi'] as num).toInt() : 0,
    );
  }

  final List<bool> lamps;
  final bool wifiConnected;
  final String ipAddress;
  final bool mqttConnected;
  final int rssi;

  LampStatus copyWith({
    List<bool>? lamps,
    bool? wifiConnected,
    String? ipAddress,
    bool? mqttConnected,
    int? rssi,
  }) {
    return LampStatus(
      lamps: lamps ?? this.lamps,
      wifiConnected: wifiConnected ?? this.wifiConnected,
      ipAddress: ipAddress ?? this.ipAddress,
      mqttConnected: mqttConnected ?? this.mqttConnected,
      rssi: rssi ?? this.rssi,
    );
  }
}
