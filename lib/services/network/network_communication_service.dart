import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/constants/app_constants.dart';
import '../../core/errors/tv_exceptions.dart';
import '../../core/logging/app_logger.dart';

class HttpResponseData {
  const HttpResponseData({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, String> headers;
  final String body;
}

/// Centralized local-network transport service for HTTP, WebSocket, TLS/TCP
/// sockets, port reachability probes, and Wake-on-LAN UDP magic packets.
///
/// All traffic stays strictly on the local Wi-Fi network without cloud relays.
class NetworkCommunicationService {
  NetworkCommunicationService({required this.logger});

  final AppLogger logger;

  HttpClient _createHttpClient({
    required Duration timeout,
    bool allowSelfSignedLanCert = true,
  }) {
    final client = HttpClient()..connectionTimeout = timeout;
    if (allowSelfSignedLanCert) {
      // Smart TVs (Samsung :8002, LG :3001, Android TV :6466/:6467) use local
      // device-generated self-signed TLS certificates bound to LAN IPs.
      client.badCertificateCallback = (cert, host, port) => true;
    }
    return client;
  }

  Future<HttpResponseData> httpGet(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = AppConstants.defaultCommandTimeout,
  }) async {
    return _httpRequest('GET', uri, headers: headers, timeout: timeout);
  }

  Future<HttpResponseData> httpPost(
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    Duration timeout = AppConstants.defaultCommandTimeout,
  }) async {
    return _httpRequest(
      'POST',
      uri,
      headers: headers,
      body: body,
      timeout: timeout,
    );
  }

  Future<HttpResponseData> httpPut(
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    Duration timeout = AppConstants.defaultCommandTimeout,
  }) async {
    return _httpRequest(
      'PUT',
      uri,
      headers: headers,
      body: body,
      timeout: timeout,
    );
  }

  Future<HttpResponseData> _httpRequest(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    required Duration timeout,
  }) async {
    final client = _createHttpClient(timeout: timeout);
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      headers?.forEach((k, v) => request.headers.set(k, v));
      if (body != null) {
        final bytes = utf8.encode(body);
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(timeout);
      final responseBody = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      final respHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        respHeaders[name.toLowerCase()] = values.join('; ');
      });
      return HttpResponseData(
        statusCode: response.statusCode,
        headers: respHeaders,
        body: responseBody,
      );
    } on TimeoutException catch (e) {
      throw TvConnectionException(
        'HTTP $method $uri timed out after ${timeout.inMilliseconds}ms.',
        cause: e,
      );
    } on SocketException catch (e) {
      throw TvConnectionException(
        'Network error reaching ${uri.host}:${uri.port}: ${e.message}',
        cause: e,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Connects a WebSocket (`ws://` or `wss://`) with support for local TV
  /// self-signed certificates and explicit timeout handling.
  Future<WebSocket> connectWebSocket(
    Uri uri, {
    Map<String, dynamic>? headers,
    Duration timeout = AppConstants.defaultConnectTimeout,
  }) async {
    final client = _createHttpClient(
      timeout: timeout,
      allowSelfSignedLanCert: true,
    );
    try {
      logger.debug('Net', 'Opening WebSocket to $uri');
      final ws = await WebSocket.connect(
        uri.toString(),
        headers: headers,
        customClient: client,
      ).timeout(timeout);
      ws.pingInterval = const Duration(seconds: 15);
      return ws;
    } on TimeoutException catch (e) {
      client.close(force: true);
      throw TvConnectionException(
        'WebSocket connection to ${uri.host}:${uri.port} timed out.',
        cause: e,
      );
    } on SocketException catch (e) {
      client.close(force: true);
      throw TvConnectionException(
        'Unable to connect to ${uri.host}:${uri.port}: ${e.message}',
        cause: e,
      );
    } on WebSocketException catch (e) {
      client.close(force: true);
      throw TvConnectionException(
        'WebSocket handshake failed for ${uri.host}:${uri.port}: ${e.message}',
        cause: e,
      );
    }
  }

  /// Opens a mutual-TLS socket (used by Android TV Remote Protocol v2).
  Future<SecureSocket> connectSecureSocket(
    String host,
    int port, {
    required SecurityContext context,
    Duration timeout = AppConstants.defaultConnectTimeout,
  }) async {
    try {
      logger.debug('Net', 'Opening TLS socket to $host:$port');
      return await SecureSocket.connect(
        host,
        port,
        context: context,
        onBadCertificate: (_) => true,
        timeout: timeout,
      );
    } on TimeoutException catch (e) {
      throw TvConnectionException(
        'TLS connection to $host:$port timed out.',
        cause: e,
      );
    } on SocketException catch (e) {
      throw TvConnectionException(
        'Unable to open TLS socket to $host:$port: ${e.message}',
        cause: e,
      );
    } on HandshakeException catch (e) {
      throw TvConnectionException(
        'TLS handshake failed with $host:$port: ${e.message}',
        cause: e,
      );
    }
  }

  /// Measures TCP round-trip latency in milliseconds, or returns null if unreachable.
  Future<int?> probeTcpPort(
    String host,
    int port, {
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final sw = Stopwatch()..start();
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      sw.stop();
      socket.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      return null;
    }
  }

  /// Sends a real Wake-on-LAN magic packet (`0xFF * 6 + MAC * 16`) over UDP
  /// broadcast to power on Smart TVs that support WoL on standby.
  Future<void> sendWakeOnLan(
    String macAddress, {
    String broadcastIp = '255.255.255.255',
    int port = AppConstants.wolPort,
  }) async {
    final cleanHex = macAddress.replaceAll(RegExp(r'[:-]'), '').trim();
    if (cleanHex.length != 12 ||
        !RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(cleanHex)) {
      throw TvException(
        'Invalid MAC address for Wake-on-LAN: $macAddress',
        code: 'INVALID_MAC',
      );
    }

    final macBytes = Uint8List(6);
    for (var i = 0; i < 6; i++) {
      macBytes[i] = int.parse(cleanHex.substring(i * 2, i * 2 + 2), radix: 16);
    }

    final packet = Uint8List(6 + 16 * 6);
    for (var i = 0; i < 6; i++) {
      packet[i] = 0xFF;
    }
    for (var i = 0; i < 16; i++) {
      packet.setRange(6 + i * 6, 6 + (i + 1) * 6, macBytes);
    }

    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    try {
      socket.broadcastEnabled = true;
      final targets = <String>{broadcastIp, '255.255.255.255'};
      for (final target in targets) {
        final addr = InternetAddress.tryParse(target);
        if (addr == null) continue;
        // Send 3 packets spaced slightly for Wi-Fi UDP reliability
        for (var attempt = 0; attempt < 3; attempt++) {
          socket.send(packet, addr, port);
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
      }
      logger.info('WoL', 'Sent Wake-on-LAN magic packet for $macAddress');
    } finally {
      socket.close();
    }
  }
}
