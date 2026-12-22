import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'credentials_store.dart';

enum UploadHealth {
  ready('Connected · Upload available'),
  expiring('Upload available · Token expires within 7 days'),
  expired('API token expired'),
  readOnly('Connected · No upload permission'),
  rejected('API token rejected or permission denied.'),
  offline('Could not reach the server'),
  unknown('Upload permission unknown'),
  disconnected('No server configured');

  const UploadHealth(this.label);
  final String label;

  static UploadHealth fromToken(Map data, DateTime now) {
    final scopes = data['scopes'];
    if (scopes is! List || scopes.any((v) => v is! String)) return unknown;
    final raw = data['expires_at'];
    final expires = raw is String ? DateTime.tryParse(raw) : null;
    if (raw != null && expires == null) return unknown;
    if (expires != null && !expires.isAfter(now)) return expired;
    if (!scopes.contains('full') && !scopes.contains('upload')) return readOnly;
    if (expires != null && expires.difference(now) <= const Duration(days: 7)) {
      return expiring;
    }
    return ready;
  }
}

final uploadHealthProvider = FutureProvider.autoDispose<UploadHealth>((
  ref,
) async {
  // One probe per visible prepare/settings view. Recheck long-lived views
  // without ever waiting for the network on the capture path.
  final timer = Timer(const Duration(minutes: 2), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  try {
    final credentials = await ref.watch(currentCredentialsProvider.future);
    if (credentials == null) return UploadHealth.disconnected;
    if (!ref.mounted) return UploadHealth.unknown;
    return await ConnectionSettings.verify(credentials);
  } on DioException catch (e) {
    return switch (e.response?.statusCode) {
      401 || 403 => UploadHealth.rejected,
      null => UploadHealth.offline,
      _ => UploadHealth.unknown,
    };
  } catch (_) {
    return UploadHealth.unknown;
  }
});

/// Tests draft credentials without changing the active connection.
class ConnectionSettings {
  static String normalizeUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('Enter a valid HTTP or HTTPS server URL.');
    }
    return uri.toString().replaceFirst(RegExp(r'/+$'), '');
  }

  static Future<UploadHealth> verify(
    SpeakrCredentials credentials, {
    Dio? client,
    bool requireLibraryRead = false,
  }) async {
    final dio =
        client ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 12),
          ),
        );
    try {
      final response = await dio.get<dynamic>(
        '${credentials.baseUrl}/api/v1/tokens/current',
        options: Options(
          followRedirects: false,
          headers: {
            'X-API-Token': credentials.token,
            'Authorization': 'Bearer ${credentials.token}',
            'Accept': 'application/json',
          },
        ),
      );
      final data = response.data;
      if (response.statusCode != 200 ||
          data is! Map ||
          data['id'] is! num ||
          data['scopes'] is! List) {
        throw const FormatException(
          'The server did not return a valid token response.',
        );
      }
      final scopes = data['scopes'] as List;
      if (requireLibraryRead &&
          !scopes.contains('read') &&
          !scopes.contains('full')) {
        throw const FormatException(
          'This token needs read access to open the library.',
        );
      }
      return UploadHealth.fromToken(data, DateTime.now());
    } finally {
      if (client == null) dio.close(force: true);
    }
  }
}
