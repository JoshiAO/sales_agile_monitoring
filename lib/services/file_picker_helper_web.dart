import 'dart:async';
import 'dart:typed_data';
// Web-only conditional implementation (same pattern as web_downloader_web.dart).
// ignore: uri_does_not_exist
import 'dart:js_util' as js_util;
import 'file_picker_helper_types.dart';

Future<PickedFileData?> pickSpreadsheetFile() {
  final completer = Completer<PickedFileData?>();
  final document = js_util.getProperty(js_util.globalThis, 'document');
  final input = js_util.callMethod(document, 'createElement', ['input']);
  js_util.setProperty(input, 'type', 'file');
  js_util.setProperty(
    input,
    'accept',
    '.xlsx,.csv,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet,text/csv',
  );

  void completeOnce(PickedFileData? value) {
    if (!completer.isCompleted) {
      completer.complete(value);
    }
  }

  final onChange = js_util.allowInterop((dynamic _) async {
    try {
      final files = js_util.getProperty(input, 'files');
      final length = (js_util.getProperty(files, 'length') as num?)?.toInt() ?? 0;
      if (length == 0) {
        completeOnce(null);
        return;
      }
      final file = js_util.callMethod(files, 'item', [0]);
      final fileName = (js_util.getProperty(file, 'name') as String?) ?? 'masterdata.xlsx';
      final bufferPromise = js_util.callMethod(file, 'arrayBuffer', const <Object?>[]);
      final arrayBuffer = await js_util.promiseToFuture<dynamic>(bufferPromise);
      final uint8Ctor = js_util.getProperty(js_util.globalThis, 'Uint8Array');
      final jsBytes = js_util.callConstructor(uint8Ctor, [arrayBuffer]);
      final byteLen = (js_util.getProperty(jsBytes, 'length') as num).toInt();
      final bytes = Uint8List(byteLen);
      for (var i = 0; i < byteLen; i++) {
        bytes[i] = (js_util.getProperty(jsBytes, i) as num).toInt();
      }
      completeOnce(PickedFileData(name: fileName, bytes: bytes));
    } catch (e) {
      if (!completer.isCompleted) {
        completer.completeError(e);
      }
    }
  });

  final onCancel = js_util.allowInterop((dynamic _) {
    completeOnce(null);
  });

  js_util.callMethod(input, 'addEventListener', ['change', onChange]);
  js_util.callMethod(input, 'addEventListener', ['cancel', onCancel]);
  js_util.callMethod(input, 'click', const <Object?>[]);

  return completer.future;
}

