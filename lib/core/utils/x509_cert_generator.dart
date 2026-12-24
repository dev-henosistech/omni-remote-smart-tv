import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart' as pc;

/// Holds a client X.509 certificate and matching RSA private key in PEM & DER.
class ClientCertificateBundle {
  const ClientCertificateBundle({
    required this.certificatePem,
    required this.privateKeyPem,
  });

  final String certificatePem;
  final String privateKeyPem;

  Uint8List get certificateDer => X509CertGenerator.pemToDer(certificatePem);
}

/// RSA public key components extracted from an X.509 DER certificate.
class RsaPublicKeyMaterial {
  const RsaPublicKeyMaterial({
    required this.modulusBytes,
    required this.exponentBytes,
  });

  /// Unsigned big-endian modulus bytes (no leading 0x00 sign byte).
  final Uint8List modulusBytes;

  /// Unsigned big-endian public exponent bytes (typically [0x01, 0x00, 0x01]).
  final Uint8List exponentBytes;
}

/// Pure-Dart RSA-2048 X.509 v3 self-signed certificate generator and ASN.1 DER
/// parser used for Android TV Remote Protocol v2 mutual TLS authentication.
class X509CertGenerator {
  X509CertGenerator._();

  /// Generates a fresh 2048-bit RSA keypair and self-signed X.509 v3 PEM cert.
  static ClientCertificateBundle generateSelfSigned({
    String commonName = 'OmniRemote',
    int bitLength = 2048,
  }) {
    final random = _secureRandom();
    final keyGen = pc.RSAKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.RSAKeyGeneratorParameters(BigInt.from(65537), bitLength, 64),
          random,
        ),
      );
    final pair = keyGen.generateKeyPair();
    final pub = pair.publicKey as pc.RSAPublicKey;
    final priv = pair.privateKey as pc.RSAPrivateKey;

    final now = DateTime.now().toUtc();
    final notBefore = now.subtract(const Duration(days: 1));
    final notAfter = now.add(const Duration(days: 3650));

    // Serial number (positive 128-bit integer)
    final serialBytes = Uint8List(16);
    final dartRng = Random.secure();
    for (var i = 0; i < serialBytes.length; i++) {
      serialBytes[i] = dartRng.nextInt(256);
    }
    serialBytes[0] &= 0x7F;
    if (serialBytes[0] == 0) serialBytes[0] = 1;

    // sha256WithRSAEncryption AlgorithmIdentifier: 1.2.840.113549.1.1.11
    final sha256WithRsaAlg = _seq([
      _oid([1, 2, 840, 113549, 1, 1, 11]),
      _null(),
    ]);

    // rsaEncryption AlgorithmIdentifier: 1.2.840.113549.1.1.1
    final rsaAlg = _seq([
      _oid([1, 2, 840, 113549, 1, 1, 1]),
      _null(),
    ]);

    // Subject / Issuer DN: CN=<commonName>, O=OmniRemote
    final dn = _seq([
      _set([
        _seq([
          _oid([2, 5, 4, 3]), // commonName
          _utf8String(commonName),
        ]),
      ]),
      _set([
        _seq([
          _oid([2, 5, 4, 10]), // organizationName
          _utf8String('OmniRemote'),
        ]),
      ]),
    ]);

    // SubjectPublicKeyInfo
    final rsaPubDer = _seq([
      _integerBigInt(pub.modulus!),
      _integerBigInt(pub.exponent!),
    ]);
    final spki = _seq([rsaAlg, _bitString(rsaPubDer)]);

    // Validity
    final validity = _seq([_utcTime(notBefore), _utcTime(notAfter)]);

    // TBSCertificate
    final tbsCert = _seq([
      _explicitTag(0, _integerInt(2)), // v3
      _integerBytes(serialBytes),
      sha256WithRsaAlg,
      dn, // issuer
      validity,
      dn, // subject
      spki,
    ]);

    // Sign TBSCertificate with SHA256withRSA
    final signer = pc.RSASigner(pc.SHA256Digest(), '0609608648016503040201')
      ..init(true, pc.PrivateKeyParameter<pc.RSAPrivateKey>(priv));
    final sig = signer.generateSignature(tbsCert);

    final certDer = _seq([tbsCert, sha256WithRsaAlg, _bitString(sig.bytes)]);

    // PKCS#1 RSAPrivateKey DER
    final p = priv.p!;
    final q = priv.q!;
    final d = priv.privateExponent!;
    final dp = d % (p - BigInt.one);
    final dq = d % (q - BigInt.one);
    final qInv = q.modInverse(p);

    final pkcs1PrivDer = _seq([
      _integerInt(0),
      _integerBigInt(priv.modulus!),
      _integerBigInt(pub.exponent!),
      _integerBigInt(d),
      _integerBigInt(p),
      _integerBigInt(q),
      _integerBigInt(dp),
      _integerBigInt(dq),
      _integerBigInt(qInv),
    ]);

    return ClientCertificateBundle(
      certificatePem: _derToPem(certDer, 'CERTIFICATE'),
      privateKeyPem: _derToPem(pkcs1PrivDer, 'RSA PRIVATE KEY'),
    );
  }

  /// Computes the Android TV Remote Protocol v2 SHA-256 pairing secret:
  /// SHA256(clientModulus || clientExponent || serverModulus || serverExponent || nonce)
  static Uint8List computeAndroidTvPairingSecret({
    required Uint8List clientCertDer,
    required Uint8List serverCertDer,
    required Uint8List pinNonceBytes,
  }) {
    final clientKey = extractRsaPublicKeyFromCertDer(clientCertDer);
    final serverKey = extractRsaPublicKeyFromCertDer(serverCertDer);

    final builder = BytesBuilder(copy: false)
      ..add(clientKey.modulusBytes)
      ..add(clientKey.exponentBytes)
      ..add(serverKey.modulusBytes)
      ..add(serverKey.exponentBytes)
      ..add(pinNonceBytes);

    return Uint8List.fromList(sha256.convert(builder.toBytes()).bytes);
  }

  /// Extracts RSA modulus & exponent bytes from an X.509 certificate DER.
  static RsaPublicKeyMaterial extractRsaPublicKeyFromCertDer(
    Uint8List certDer,
  ) {
    final certSeq = _readTlv(certDer, 0);
    if (certSeq.tag != 0x30) {
      throw const FormatException('Invalid X.509 DER: expected SEQUENCE');
    }

    // First child of Certificate is TBSCertificate (SEQUENCE)
    final tbs = _readTlv(certDer, certSeq.valueOffset);
    if (tbs.tag != 0x30) {
      throw const FormatException('Invalid X.509 DER: missing TBSCertificate');
    }

    var cursor = tbs.valueOffset;
    final tbsEnd = tbs.endOffset;

    // Optional version [0] EXPLICIT
    var field = _readTlv(certDer, cursor);
    if (field.tag == 0xA0) {
      cursor = field.endOffset;
      field = _readTlv(certDer, cursor);
    }
    // serialNumber (INTEGER)
    cursor = field.endOffset;
    // signature (AlgorithmIdentifier)
    cursor = _readTlv(certDer, cursor).endOffset;
    // issuer (Name)
    cursor = _readTlv(certDer, cursor).endOffset;
    // validity (Validity)
    cursor = _readTlv(certDer, cursor).endOffset;
    // subject (Name)
    cursor = _readTlv(certDer, cursor).endOffset;

    if (cursor >= tbsEnd) {
      throw const FormatException('Invalid X.509 DER: missing SPKI');
    }

    // subjectPublicKeyInfo (SEQUENCE { algorithm, subjectPublicKey BIT STRING })
    final spki = _readTlv(certDer, cursor);
    final alg = _readTlv(certDer, spki.valueOffset);
    final bitString = _readTlv(certDer, alg.endOffset);
    if (bitString.tag != 0x03 || bitString.length < 2) {
      throw const FormatException(
        'Invalid X.509 DER: expected BIT STRING in SPKI',
      );
    }

    // Skip unused-bits byte (first byte of BIT STRING content)
    final pubKeyOffset = bitString.valueOffset + 1;
    final pubKeySeq = _readTlv(certDer, pubKeyOffset);
    if (pubKeySeq.tag != 0x30) {
      throw const FormatException(
        'Invalid X.509 DER: expected RSAPublicKey SEQUENCE',
      );
    }

    final modulusTlv = _readTlv(certDer, pubKeySeq.valueOffset);
    final exponentTlv = _readTlv(certDer, modulusTlv.endOffset);

    return RsaPublicKeyMaterial(
      modulusBytes: _stripLeadingZero(
        certDer.sublist(modulusTlv.valueOffset, modulusTlv.endOffset),
      ),
      exponentBytes: _stripLeadingZero(
        certDer.sublist(exponentTlv.valueOffset, exponentTlv.endOffset),
      ),
    );
  }

  static Uint8List pemToDer(String pem) {
    final cleaned = pem
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith('-----'))
        .join();
    return Uint8List.fromList(base64.decode(cleaned));
  }

  static Uint8List _stripLeadingZero(Uint8List bytes) {
    var start = 0;
    while (start < bytes.length - 1 && bytes[start] == 0) {
      start++;
    }
    return Uint8List.sublistView(bytes, start);
  }

  static pc.FortunaRandom _secureRandom() {
    final rng = pc.FortunaRandom();
    final dartRng = Random.secure();
    final seed = Uint8List(32);
    for (var i = 0; i < seed.length; i++) {
      seed[i] = dartRng.nextInt(256);
    }
    rng.seed(pc.KeyParameter(seed));
    return rng;
  }

  static String _derToPem(Uint8List der, String label) {
    final b64 = base64.encode(der);
    final lines = <String>['-----BEGIN $label-----'];
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 < b64.length) ? i + 64 : b64.length;
      lines.add(b64.substring(i, end));
    }
    lines.add('-----END $label-----');
    return '${lines.join('\n')}\n';
  }

  // --- Minimal ASN.1 DER encoder helpers ---

  static Uint8List _tlv(int tag, Uint8List value) {
    final lenBytes = _encodeLength(value.length);
    final out = Uint8List(1 + lenBytes.length + value.length);
    out[0] = tag;
    out.setRange(1, 1 + lenBytes.length, lenBytes);
    out.setRange(1 + lenBytes.length, out.length, value);
    return out;
  }

  static Uint8List _encodeLength(int length) {
    if (length < 0x80) return Uint8List.fromList([length]);
    final bytes = <int>[];
    var v = length;
    while (v > 0) {
      bytes.insert(0, v & 0xFF);
      v >>= 8;
    }
    return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
  }

  static Uint8List _seq(List<Uint8List> items) {
    final b = BytesBuilder(copy: false);
    for (final item in items) {
      b.add(item);
    }
    return _tlv(0x30, b.toBytes());
  }

  static Uint8List _set(List<Uint8List> items) {
    final b = BytesBuilder(copy: false);
    for (final item in items) {
      b.add(item);
    }
    return _tlv(0x31, b.toBytes());
  }

  static Uint8List _explicitTag(int tagNumber, Uint8List inner) =>
      _tlv(0xA0 | tagNumber, inner);

  static Uint8List _null() => Uint8List.fromList([0x05, 0x00]);

  static Uint8List _utf8String(String value) =>
      _tlv(0x0C, Uint8List.fromList(utf8.encode(value)));

  static Uint8List _bitString(Uint8List data) {
    final out = Uint8List(data.length + 1);
    out[0] = 0x00; // 0 unused bits
    out.setRange(1, out.length, data);
    return _tlv(0x03, out);
  }

  static Uint8List _integerInt(int value) => _integerBigInt(BigInt.from(value));

  static Uint8List _integerBigInt(BigInt value) {
    if (value == BigInt.zero) {
      return _tlv(0x02, Uint8List.fromList([0]));
    }
    final bytes = <int>[];
    var v = value;
    while (v > BigInt.zero) {
      bytes.insert(0, (v & BigInt.from(0xFF)).toInt());
      v = v >> 8;
    }
    if ((bytes.first & 0x80) != 0) {
      bytes.insert(0, 0x00);
    }
    return _tlv(0x02, Uint8List.fromList(bytes));
  }

  static Uint8List _integerBytes(Uint8List unsignedBytes) {
    if (unsignedBytes.isEmpty) {
      return _tlv(0x02, Uint8List.fromList([0]));
    }
    if ((unsignedBytes.first & 0x80) != 0) {
      final padded = Uint8List(unsignedBytes.length + 1);
      padded[0] = 0;
      padded.setRange(1, padded.length, unsignedBytes);
      return _tlv(0x02, padded);
    }
    return _tlv(0x02, unsignedBytes);
  }

  static Uint8List _oid(List<int> arcs) {
    final out = <int>[arcs[0] * 40 + arcs[1]];
    for (var i = 2; i < arcs.length; i++) {
      var val = arcs[i];
      if (val == 0) {
        out.add(0);
        continue;
      }
      final stack = <int>[];
      while (val > 0) {
        stack.insert(0, val & 0x7F);
        val >>= 7;
      }
      for (var j = 0; j < stack.length - 1; j++) {
        out.add(stack[j] | 0x80);
      }
      out.add(stack.last);
    }
    return _tlv(0x06, Uint8List.fromList(out));
  }

  static Uint8List _utcTime(DateTime dt) {
    final u = dt.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final s =
        '${two(u.year % 100)}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
    return _tlv(0x17, Uint8List.fromList(ascii.encode(s)));
  }

  static _Asn1Tlv _readTlv(Uint8List data, int offset) {
    final tag = data[offset];
    var cursor = offset + 1;
    var length = data[cursor++];
    if ((length & 0x80) != 0) {
      final numBytes = length & 0x7F;
      length = 0;
      for (var i = 0; i < numBytes; i++) {
        length = (length << 8) | data[cursor++];
      }
    }
    return _Asn1Tlv(
      tag: tag,
      valueOffset: cursor,
      length: length,
      endOffset: cursor + length,
    );
  }
}

class _Asn1Tlv {
  const _Asn1Tlv({
    required this.tag,
    required this.valueOffset,
    required this.length,
    required this.endOffset,
  });

  final int tag;
  final int valueOffset;
  final int length;
  final int endOffset;
}
