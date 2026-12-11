import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/lamp_status.dart';

class NetworkService {
  NetworkService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const Duration _timeout = Duration(seconds: 4);

  Uri _buildUri(String host, String path, [Map<String, String>? query]) {
    var cleaned = host.trim();
    cleaned = cleaned.replaceFirst(RegExp(r'^https?://'), '');
    if (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    return Uri.http(cleaned, path, query);
  }

  Future<LampStatus> fetchStatus(String host) async {
    final uri = _buildUri(host, '/status');
    final res = await _client.get(uri).timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}: Failed to get status');
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    return LampStatus.fromJson(decoded);
  }

  Future<LampStatus> setRelay(String host, int id, bool state) =>
      setLamp(host, id, state);

  Future<LampStatus> setAllRelays(String host, bool state) =>
      setAll(host, state);

  Future<LampStatus> setLamp(String host, int id, bool state) async {
    final uri = _buildUri(host, '/relay', {
      'id': '$id',
      'state': state ? '1' : '0',
    });
    final res = await _client.get(uri).timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}: Failed to set lamp $id');
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    return LampStatus.fromJson(decoded);
  }

  Future<LampStatus> setAll(String host, bool state) async {
    final uri = _buildUri(host, '/relay', {
      'id': 'all',
      'state': state ? '1' : '0',
    });
    final res = await _client.get(uri).timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('HTTP ${res.statusCode}: Failed to set all lamps');
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    return LampStatus.fromJson(decoded);
  }

  void dispose() {
    _client.close();
  }
}
