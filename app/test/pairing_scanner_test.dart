import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/pairing_scanner.dart';

const _url = 'https://unit.invalid/one/two/';
const _code = '0123456789abcdef0123456789abcdef';
String _invite({String url = _url, String code = _code}) =>
    jsonEncode({'url': url, 'code': code});

BarcodeCapture _capture(List<String> values) => BarcodeCapture(
  barcodes: [
    for (final value in values)
      Barcode(format: BarcodeFormat.qrCode, rawValue: value),
  ],
);

class _Picker extends ImagePickerPlatform {
  Future<XFile?> selection = Future.value(null);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) {
    expect(source, ImageSource.gallery);
    expect(options.requestFullMetadata, isFalse);
    return selection;
  }
}

class _Scanner extends MobileScannerPlatform {
  BarcodeCapture? result;

  @override
  Stream<BarcodeCapture?> get barcodesStream => const Stream.empty();
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Future<Never> start(Object options) async =>
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      );

  @override
  Future<BarcodeCapture?> analyzeImage(
    String path, {
    List<BarcodeFormat> formats = const [],
  }) async {
    expect(path, 'screenshot.png');
    expect(formats, [BarcodeFormat.qrCode]);
    return result;
  }

  @override
  Future<void> dispose() async {}
  @override
  Future<void> stop() async {}
}

void main() {
  test('Pairing QR uses the same URL and code rules as manual pairing', () {
    expect(parsePairingInvite(_invite()), (
      server: Uri.parse(_url),
      code: _code,
    ));
    for (final input in [
      null,
      'not JSON',
      '[]',
      '{"url": 5, "code": null}',
      _invite(url: 'http://unit.invalid'),
      _invite(url: 'https://unit.invalid/../'),
      _invite(url: 'https://example.com/?foo=1'),
      _invite(code: 'abcd'),
    ]) {
      expect(parsePairingInvite(input), isNull);
    }
  });

  late _Scanner scanner;
  late _Picker picker;

  Future<void> open(WidgetTester tester) async {
    final oldPicker = ImagePickerPlatform.instance;
    final oldScanner = MobileScannerPlatform.instance;
    ImagePickerPlatform.instance = picker = _Picker();
    MobileScannerPlatform.instance = scanner = _Scanner();
    final box = Inbox('device', Api(Uri.parse(_url)), File('unused'));
    addTearDown(() {
      ImagePickerPlatform.instance = oldPicker;
      MobileScannerPlatform.instance = oldScanner;
      box.dispose();
    });
    await tester.pumpWidget(MaterialApp(home: PairView(previous: box)));
    await tester.tap(find.text('扫描配对二维码'));
    await tester.pumpAndSettle();
  }

  testWidgets('Scanner fills the viewport and accepts a single camera result', (
    tester,
  ) async {
    await open(tester);
    expect(find.byType(AppBar), findsNothing);
    final view = find.byType(MobileScanner);
    final camera = tester.widget<MobileScanner>(view);
    final bounds = tester.getRect(view);
    expect(bounds, tester.getRect(find.byType(ScanView)));
    expect(camera.scanWindow!.center, bounds.center);
    expect(camera.scanWindow!.height, camera.scanWindow!.width);
    expect(
      tester.getCenter(find.byTooltip('从相册选取')).dx,
      greaterThan(bounds.center.dx),
    );
    camera.onDetect!(_capture(['not a pairing QR']));
    await tester.pump();
    expect(find.text('未识别到有效的羽铃配对码'), findsOneWidget);
    camera.onDetect!(_capture([_invite(), _invite()]));
    camera.onDetect!(_capture([_invite(url: 'https://other.invalid/')]));
    await tester.pumpAndSettle();
    expect(find.text(_url), findsOneWidget);
    expect(find.text(_code), findsOneWidget);
    expect(find.text('确认配对'), findsOneWidget);
  });

  testWidgets(
    'Photos work without camera access, cancel and errors allow retry',
    (tester) async {
      await open(tester);
      expect(find.text('打开设置'), findsOneWidget);
      final gallery = find.byTooltip('从相册选取');
      await tester.tap(gallery);
      await tester.pumpAndSettle();
      expect(gallery, findsOneWidget);
      picker.selection = Future.value(XFile('screenshot.png'));
      await tester.tap(gallery);
      await tester.pumpAndSettle();
      expect(find.text('图片中未找到二维码，请重新选择'), findsOneWidget);
      scanner.result = _capture([
        _invite(),
        _invite(url: 'https://other.invalid/'),
      ]);
      await tester.tap(gallery);
      await tester.pumpAndSettle();
      expect(find.text('发现多个配对码，请只保留一个'), findsOneWidget);
      final pending = Completer<XFile?>();
      picker.selection = pending.future;
      scanner.result = _capture(['unrelated', _invite()]);
      await tester.tap(gallery);
      await tester.pump();
      tester.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!(
        _capture([_invite(url: 'https://other.invalid/')]),
      );
      pending.complete(XFile('screenshot.png'));
      await tester.pumpAndSettle();
      expect(find.text(_url), findsOneWidget);
      expect(find.text(_code), findsOneWidget);
      expect(find.text('确认配对'), findsOneWidget);
    },
  );

  testWidgets('Closing the scanner preserves manually entered text', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, _url);
    await tester.tap(find.text('扫描配对二维码'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text(_url), findsOneWidget);
  });
}
