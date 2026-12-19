import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/backup.dart';
import 'package:share_plus/share_plus.dart' show XFile;

/// The file I/O around backups (core/backup.dart): save, share, and the
/// restore picker. The crypto is covered by its own tests; these pin the
/// plumbing a restore depends on, including hostile or broken files.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  const share = MethodChannel('dev.fluttercommunity.plus/share');

  late Directory temp;
  late _FakeFilePicker picker;
  late List<MethodCall> shareCalls;
  String shareAnswer = 'com.example.target';

  setUp(() {
    temp = Directory.systemTemp.createTempSync('poolland_backup_test');
    picker = _FakeFilePicker();
    FilePickerPlatform.instance = picker;
    shareCalls = [];
    shareAnswer = 'com.example.target';
    messenger.setMockMethodCallHandler(pathProvider, (call) async {
      if (call.method == 'getTemporaryDirectory') return temp.path;
      return null;
    });
    messenger.setMockMethodCallHandler(share, (call) async {
      shareCalls.add(call);
      return shareAnswer;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(pathProvider, null);
    messenger.setMockMethodCallHandler(share, null);
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  final backup = <String, dynamic>{
    'app': 'poolland',
    'version': 7,
    'customers': [
      {'id': 'c1', 'name': 'علی', 'note': 'emoji 🚀 and "quotes"'},
    ],
    'transactions': <Object?>[],
  };

  group('export', () {
    test('saveToDevice hands UTF-8 bytes and the mime type to the picker',
        () async {
      final content = jsonEncode(backup);
      picker.saveResult = Uri.parse('content://saved/backup.json');

      final ok = await Backup.saveToDevice(
        fileName: 'poolland-backup.json',
        content: content,
      );

      expect(ok, isTrue);
      expect(picker.savedName, 'poolland-backup.json');
      expect(picker.savedMime, 'application/json');
      expect(utf8.decode(picker.savedBytes!), content);
    });

    test('a cancelled save dialog reports false', () async {
      picker.saveResult = null;
      expect(
        await Backup.saveToDevice(fileName: 'b.json', content: '{}'),
        isFalse,
      );
      expect(
        await Backup.saveBytes(fileName: 'r.pdf', bytes: const [1, 2, 3]),
        isFalse,
      );
    });

    test('shareFile writes the file to temp and shares exactly it', () async {
      final content = jsonEncode(backup);

      final ok = await Backup.shareFile(
        fileName: 'poolland-backup.json',
        content: content,
      );

      expect(ok, isTrue);
      final args = shareCalls.single.arguments as Map;
      final paths = (args['paths'] as List).cast<String>();
      expect(paths, hasLength(1));
      expect(paths.single, startsWith(temp.path));
      expect(File(paths.single).readAsStringSync(), content);
      expect(args['mimeTypes'], ['application/json']);
    });

    test('shareBytes keeps binary content intact', () async {
      final bytes = List<int>.generate(512, (i) => i % 256);
      final ok = await Backup.shareBytes(
        fileName: 'report.pdf',
        bytes: bytes,
        mimeType: 'application/pdf',
      );
      expect(ok, isTrue);
      final path =
          ((shareCalls.single.arguments as Map)['paths'] as List).single
              as String;
      expect(File(path).readAsBytesSync(), bytes);
    });

    test('a dismissed share sheet reports false', () async {
      shareAnswer = '';
      expect(
        await Backup.shareFile(fileName: 'b.json', content: '{}'),
        isFalse,
      );
    });
  });

  group('import (pickJsonContent)', () {
    test('restores what export wrote (round trip)', () async {
      await Backup.shareFile(
        fileName: 'poolland-backup.json',
        content: jsonEncode(backup),
      );
      final path =
          ((shareCalls.single.arguments as Map)['paths'] as List).single
              as String;
      picker.pickResult = _FakeFile(
        'poolland-backup.json',
        File(path).readAsBytesSync(),
      );

      final restored = await Backup.pickJsonContent();

      expect(restored, backup);
      expect(picker.pickedType, FileType.custom);
      expect(picker.pickedExtensions, ['json']);
    });

    test('a cancelled picker returns null', () async {
      picker.pickResult = null;
      expect(await Backup.pickJsonContent(), isNull);
    });

    test('JSON that is not an object returns null', () async {
      for (final text in ['[]', '[1,2]', '"text"', '42', 'null', 'true']) {
        picker.pickResult = _FakeFile('b.json', utf8.encode(text));
        expect(await Backup.pickJsonContent(), isNull, reason: text);
      }
    });

    test('broken files throw FormatException (the restore UI reports it)',
        () async {
      for (final bytes in <List<int>>[
        const [],
        utf8.encode('{"app": "poolland",'),
        utf8.encode('not json'),
        const [0xff, 0xfe, 0x00, 0x7b],
      ]) {
        picker.pickResult = _FakeFile('b.json', bytes);
        await expectLater(
          Backup.pickJsonContent(),
          throwsFormatException,
          reason: '$bytes',
        );
      }
    });

    test('malformed UTF-8 inside a valid object is tolerated', () async {
      final bytes = [
        ...utf8.encode('{"name": "a'),
        0xff,
        ...utf8.encode('b"}'),
      ];
      picker.pickResult = _FakeFile('b.json', bytes);
      final data = await Backup.pickJsonContent();
      expect(data, isNotNull);
      expect(data!['name'], 'a\uFFFDb');
    });

    test('a UTF-8 BOM (Windows editors) is tolerated', () async {
      picker.pickResult = _FakeFile('b.json', [
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode('{"a": 1}'),
      ]);
      expect(await Backup.pickJsonContent(), {'a': 1});
    });
  });
}

final class _FakeFile extends PlatformFile {
  _FakeFile(this.name, List<int> bytes) : _bytes = Uint8List.fromList(bytes);

  @override
  final String name;
  final Uint8List _bytes;

  @override
  Uri get uri => Uri.parse('content://picked/$name');

  @override
  XFile get xFile => XFile.fromData(_bytes, name: name);

  @override
  int? lengthSync() => _bytes.length;

  @override
  Future<int?> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(_bytes);
}

class _FakeFilePicker extends FilePickerPlatform {
  Uri? saveResult;
  String? savedName;
  String? savedMime;
  Uint8List? savedBytes;

  PlatformFile? pickResult;
  FileType? pickedType;
  List<String>? pickedExtensions;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    savedName = fileName;
    savedMime = mimeType;
    savedBytes = bytes;
    return saveResult;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    pickedType = type;
    pickedExtensions = allowedExtensions;
    return pickResult;
  }
}
