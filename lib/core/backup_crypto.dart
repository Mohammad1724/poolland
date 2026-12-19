import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Passphrase-encrypted backup envelope.
///
/// The plain backup is a JSON document the user may share through a
/// messaging app, so an encrypted option matters: anyone who obtains the
/// file should learn nothing without the passphrase, and a tampered file
/// must be rejected instead of restored.
///
/// Construction (only vetted primitives from package:crypto are used; the
/// app deliberately takes no new dependency for this):
///
///  * Key derivation: PBKDF2-HMAC-SHA256, random 16-byte salt,
///    [iterations] rounds, 32-byte master key.
///  * Separate encryption/MAC keys are derived from the master key with
///    HMAC under distinct labels, so the two never share key material.
///  * Encryption: HMAC-SHA256 in counter mode as a keystream PRF
///    (block i = HMAC(encKey, nonce ‖ uint64be(i))), XORed with the
///    UTF-8 JSON. The nonce is a fresh random 16 bytes per file, so a
///    keystream is never reused under the same passphrase+salt.
///  * Integrity: encrypt-then-MAC. The tag is HMAC-SHA256 over the format
///    label, iteration count, salt, nonce and ciphertext, compared in
///    constant time before any decryption is attempted. A wrong
///    passphrase and a tampered file therefore fail identically.
///
/// The envelope is still JSON (`.json` extension, restorable through the
/// same file picker), but carries no ledger fields in clear text — not
/// even record counts.
abstract final class BackupCrypto {
  static const String format = 'poolland-encrypted-backup';
  static const int version = 1;

  /// PBKDF2 rounds for new files. Pure-Dart HMAC makes the OWASP
  /// 600k-round figure cost several seconds on a phone; 210k is the
  /// previous OWASP recommendation and keeps export/restore near a
  /// second while staying expensive to brute-force offline.
  static const int iterations = 210000;

  /// Accepted range when reading a file: below this the file was not
  /// produced by a real export; above it a hostile file could make the
  /// restore hang for minutes (KDF denial of service).
  static const int minIterations = 10000;
  static const int maxIterations = 2000000;

  static const int minPassphraseLength = 8;

  static final Random _random = Random.secure();

  /// Whether [data] is an encrypted envelope rather than a plain backup.
  static bool isEncrypted(Map<String, dynamic> data) =>
      data['format'] == format || data['encrypted'] == true;

  /// Encrypt [backup] (the plain export map) under [passphrase].
  ///
  /// [salt]/[nonce] exist for deterministic tests; production callers
  /// leave them null so fresh random values are generated per file.
  static Map<String, dynamic> encrypt(
    Map<String, dynamic> backup,
    String passphrase, {
    List<int>? salt,
    List<int>? nonce,
    int kdfIterations = iterations,
  }) {
    if (passphrase.length < minPassphraseLength) {
      throw ArgumentError.value(
        passphrase.length,
        'passphrase',
        'Passphrase must be at least $minPassphraseLength characters',
      );
    }
    final saltBytes = salt ?? _randomBytes(16);
    final nonceBytes = nonce ?? _randomBytes(16);
    final keys = _deriveKeys(passphrase, saltBytes, kdfIterations);
    final plain = utf8.encode(jsonEncode(backup));
    final cipher = _xorKeystream(plain, keys.enc, nonceBytes);
    final tag = _tag(keys.mac, kdfIterations, saltBytes, nonceBytes, cipher);
    return <String, dynamic>{
      'app': 'vpn_ledger',
      'format': format,
      'version': version,
      'encrypted': true,
      'kdf': <String, dynamic>{
        'name': 'PBKDF2-HMAC-SHA256',
        'iterations': kdfIterations,
        'salt': base64.encode(saltBytes),
      },
      'cipher': <String, dynamic>{
        'name': 'HMAC-SHA256-CTR+HMAC-SHA256',
        'nonce': base64.encode(nonceBytes),
      },
      'ciphertext': base64.encode(cipher),
      'tag': base64.encode(tag),
    };
  }

  /// Decrypt an envelope produced by [encrypt].
  ///
  /// Throws [FormatException] for a malformed envelope, a wrong
  /// passphrase, or any tampering — the caller cannot (and need not)
  /// distinguish those cases.
  static Map<String, dynamic> decrypt(
    Map<String, dynamic> envelope,
    String passphrase,
  ) {
    FormatException bad([String detail = '']) =>
        FormatException('Wrong passphrase or damaged encrypted backup.$detail');

    if (envelope['format'] != format) throw bad();
    if (envelope['version'] != version) {
      throw FormatException(
        'Unsupported encrypted backup version: ${envelope['version']}.',
      );
    }
    final kdf = envelope['kdf'];
    final cipherInfo = envelope['cipher'];
    if (kdf is! Map || cipherInfo is! Map) throw bad();
    final kdfIterations = kdf['iterations'];
    if (kdfIterations is! num ||
        kdfIterations != kdfIterations.roundToDouble() ||
        kdfIterations < minIterations ||
        kdfIterations > maxIterations) {
      throw bad();
    }
    final salt = _decodeBase64(kdf['salt'], bad);
    final nonce = _decodeBase64(cipherInfo['nonce'], bad);
    final cipher = _decodeBase64(envelope['ciphertext'], bad);
    final tag = _decodeBase64(envelope['tag'], bad);
    if (salt.length < 8 || nonce.length < 8 || tag.length != 32) {
      throw bad();
    }

    final keys = _deriveKeys(passphrase, salt, kdfIterations.toInt());
    final expected = _tag(keys.mac, kdfIterations.toInt(), salt, nonce, cipher);
    if (!_constantTimeEquals(expected, tag)) throw bad();

    final plain = _xorKeystream(cipher, keys.enc, nonce);
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(plain));
    } catch (_) {
      throw bad();
    }
    if (decoded is! Map) throw bad();
    return Map<String, dynamic>.from(decoded);
  }

  /// Bundle entry points for `compute()`: PBKDF2 at [iterations] rounds
  /// would visibly freeze the UI if run on the main isolate.
  static Map<String, dynamic> encryptBundle(Map<String, dynamic> args) =>
      encrypt(
        Map<String, dynamic>.from(args['backup'] as Map),
        args['passphrase'] as String,
      );

  static Map<String, dynamic> decryptBundle(Map<String, dynamic> args) =>
      decrypt(
        Map<String, dynamic>.from(args['envelope'] as Map),
        args['passphrase'] as String,
      );

  // ------------------------------------------------------------------

  static List<int> _randomBytes(int count) =>
      List<int>.generate(count, (_) => _random.nextInt(256));

  static List<int> _decodeBase64(
    Object? value,
    FormatException Function() bad,
  ) {
    if (value is! String || value.isEmpty) throw bad();
    try {
      return base64.decode(value);
    } catch (_) {
      throw bad();
    }
  }

  static ({List<int> enc, List<int> mac}) _deriveKeys(
    String passphrase,
    List<int> salt,
    int kdfIterations,
  ) {
    final master = _pbkdf2(utf8.encode(passphrase), salt, kdfIterations, 32);
    List<int> labelled(String label) =>
        Hmac(sha256, master).convert(utf8.encode(label)).bytes;
    return (
      enc: labelled('poolland-backup-enc-v1'),
      mac: labelled('poolland-backup-mac-v1'),
    );
  }

  /// PBKDF2-HMAC-SHA256 (RFC 2898) for a [keyLength]-byte derived key.
  static List<int> _pbkdf2(
    List<int> password,
    List<int> salt,
    int iterations,
    int keyLength,
  ) {
    final hmac = Hmac(sha256, password);
    final out = BytesBuilder(copy: false);
    var blockIndex = 1;
    while (out.length < keyLength) {
      final block = Uint8List(4)
        ..buffer.asByteData().setUint32(0, blockIndex, Endian.big);
      var u = hmac.convert([...salt, ...block]).bytes;
      final t = List<int>.from(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      out.add(t);
      blockIndex++;
    }
    return out.takeBytes().sublist(0, keyLength);
  }

  static List<int> _xorKeystream(
    List<int> input,
    List<int> encKey,
    List<int> nonce,
  ) {
    final hmac = Hmac(sha256, encKey);
    final out = Uint8List(input.length);
    var offset = 0;
    var counter = 0;
    while (offset < input.length) {
      // Big-endian 64-bit counter written as two 32-bit halves:
      // ByteData.setUint64 throws UnsupportedError under dart2js (web).
      // Same bytes on every platform, so existing backups still decrypt.
      final counterBytes = Uint8List(8);
      final view = counterBytes.buffer.asByteData();
      view.setUint32(0, (counter ~/ 0x100000000) & 0xFFFFFFFF, Endian.big);
      view.setUint32(4, counter & 0xFFFFFFFF, Endian.big);
      final block = hmac.convert([...nonce, ...counterBytes]).bytes;
      final take = min(block.length, input.length - offset);
      for (var i = 0; i < take; i++) {
        out[offset + i] = input[offset + i] ^ block[i];
      }
      offset += take;
      counter++;
    }
    return out;
  }

  static List<int> _tag(
    List<int> macKey,
    int kdfIterations,
    List<int> salt,
    List<int> nonce,
    List<int> cipher,
  ) {
    final iterationBytes = Uint8List(4)
      ..buffer.asByteData().setUint32(0, kdfIterations, Endian.big);
    return Hmac(sha256, macKey).convert([
      ...utf8.encode('$format-v$version'),
      ...iterationBytes,
      ...salt,
      ...nonce,
      ...cipher,
    ]).bytes;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}
