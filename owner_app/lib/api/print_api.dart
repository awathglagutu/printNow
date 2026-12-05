import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/print_job.dart';

class ApiException implements Exception {
  const ApiException(this.statusCode, this.message);

  /// 0 means the host could not be reached at all.
  final int statusCode;
  final String message;

  bool get isUnauthorized => statusCode == 401;
  bool get isNetwork => statusCode == 0;

  @override
  String toString() => message;
}

class JobsSnapshot {
  const JobsSnapshot(this.jobs, this.pendingCount);
  final List<PrintJob> jobs;
  final int pendingCount;
}

/// Thin client for the PrintNow server. Every owner call sends X-Print-Pin.
class PrintApi {
  PrintApi({required this.baseUrl, this.pin, http.Client? client}) : _client = client ?? http.Client();

  final String baseUrl;
  final String? pin;
  final http.Client _client;

  static const _timeout = Duration(seconds: 12);
  static const _previewTimeout = Duration(seconds: 60);

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: query);

  Map<String, String> get _headers => {
        'Accept': 'application/json',
        if (pin != null) 'X-Print-Pin': pin!,
      };

  Future<http.Response> _send(Future<http.Response> Function() request, {Duration? timeout}) async {
    try {
      final response = await request().timeout(timeout ?? _timeout);
      if (response.statusCode >= 200 && response.statusCode < 300) return response;
      throw ApiException(response.statusCode, _detail(response));
    } on ApiException {
      rethrow;
    } on TimeoutException {
      throw const ApiException(0, 'The host took too long to respond.');
    } on SocketException {
      throw const ApiException(0, 'Can\'t reach the host. Is the PC and tunnel running?');
    } on http.ClientException {
      // http's IOClient wraps socket errors in ClientException.
      throw const ApiException(0, 'Can\'t reach the host. Is the PC and tunnel running?');
    } on HandshakeException {
      throw const ApiException(0, 'Secure connection failed. Check the URL.');
    }
  }

  String _detail(http.Response response) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map && body['detail'] != null) {
        final detail = body['detail'];
        if (detail is String) return detail;
        if (detail is List && detail.isNotEmpty && detail.first is Map) {
          return '${(detail.first as Map)['msg']}';
        }
      }
    } catch (_) {/* not JSON */}
    switch (response.statusCode) {
      case 401:
        return 'Invalid or missing print PIN';
      case 404:
        return 'Not found — is this a PrintNow server?';
      case 429:
        return 'Too many attempts. Wait a few minutes.';
      case 502:
      case 503:
      case 530:
        return 'The tunnel is up but the print server is not responding.';
      default:
        return 'Request failed (${response.statusCode})';
    }
  }

  Map<String, dynamic> _json(http.Response response) {
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is Map<String, dynamic>) return decoded;
    throw const ApiException(500, 'Unexpected response from server');
  }

  Future<HealthInfo> health() async {
    final response = await _send(() => _client.get(_uri('/api/health'), headers: {'Accept': 'application/json'}));
    return HealthInfo.fromJson(_json(response));
  }

  Future<void> verifyPin() async {
    await _send(() => _client.post(_uri('/api/auth/verify'), headers: _headers));
  }

  Future<JobsSnapshot> jobs({int limit = 50}) async {
    final response = await _send(() => _client.get(_uri('/api/jobs', {'limit': '$limit'}), headers: _headers));
    final body = _json(response);
    final list = (body['jobs'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(PrintJob.fromJson)
        .toList();
    final pending = body['pending_count'] is int
        ? body['pending_count'] as int
        : list.where((j) => j.status == JobStatus.pendingApproval).length;
    return JobsSnapshot(list, pending);
  }

  Future<PrintJob> _postJob(String path, [Map<String, dynamic>? body]) async {
    final response = await _send(() => _client.post(
          _uri(path),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode(body ?? const {}),
        ));
    return PrintJob.fromJson(_json(response));
  }

  Future<PrintJob> approve(int id, {String? printerName}) => _postJob(
        '/api/jobs/$id/approve',
        printerName == null || printerName == 'default' ? null : {'printer_name': printerName},
      );

  Future<PrintJob> reject(int id, String reason) => _postJob('/api/jobs/$id/reject', {'reason': reason});

  Future<PrintJob> retry(int id) => _postJob('/api/jobs/$id/retry');

  Future<void> delete(int id) async {
    await _send(() => _client.delete(_uri('/api/jobs/$id'), headers: _headers));
  }

  Future<Uint8List> preview(int id) async {
    final response = await _send(
      () => _client.get(_uri('/api/jobs/$id/preview'), headers: {..._headers, 'Accept': 'application/pdf'}),
      timeout: _previewTimeout,
    );
    return response.bodyBytes;
  }

  Future<List<String>> printers() async {
    final response = await _send(() => _client.get(_uri('/api/printers'), headers: _headers));
    return (_json(response)['printers'] as List? ?? const []).map((e) => '$e').toList();
  }
}
