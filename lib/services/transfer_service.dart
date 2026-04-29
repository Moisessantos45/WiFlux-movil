import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

class TransferService {
  ServerSocket? _serverSocket;
  String? targetIp;
  bool isRunning = false;
  Future<String?> Function(String fileName)? onRequestDestination;

  final StreamController<Map<String, dynamic>> _progressController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get progressStream => _progressController.stream;

  Future<void> startServer() async {
    await stopServer();
    try {
      _serverSocket = await ServerSocket.bind(InternetAddress.anyIPv4, 5050);
      isRunning = true;
      _serverSocket!.listen(_handleConnection);
    } catch (e) {
      _emitStatus('error', e.toString());
    }
  }

  Future<void> stopServer() async {
    isRunning = false;
    await _serverSocket?.close();
    _serverSocket = null;
  }

  void _emitStatus(String stage, String message) {
    _progressController.add({'type': 'status', 'stage': stage, 'message': message});
  }

  void _emitProgress(String fileName, int sent, int total) {
    _progressController.add({
      'type': 'progress',
      'fileName': fileName,
      'sentBytes': sent,
      'totalBytes': total,
      'percent': total > 0 ? (sent / total) : 0.0,
    });
  }

  void _handleConnection(Socket socket) async {
    String? transferId;
    String? fileName;
    int totalSize = 0;
    int receivedBytes = 0;
    File? tempFile;
    IOSink? fileSink;
    String? finalDestPath;
    Digest? fileDigest;
    var hashInput = sha256.startChunkedConversion(ChunkedConversionSink<Digest>.withCallback((accumulated) {
      fileDigest = accumulated.first;
    }));

    try {
      await for (final line in socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
        final msg = jsonDecode(line);
        final type = msg['type'];
        final payload = msg['payload'];

        if (type == 'transfer_request') {
          String? destFolder;
          if (onRequestDestination != null) {
            destFolder = await onRequestDestination!(payload['fileName'] ?? 'archivo');
          }

          if (destFolder == null) {
            socket.writeln(jsonEncode({
              'type': 'transfer_response',
              'payload': {'accepted': false, 'reason': 'No se seleccionó carpeta destino'}
            }));
            await socket.flush();
            socket.close();
            return;
          }

          transferId = payload['transferId'];
          fileName = payload['fileName'];
          totalSize = payload['size'];

          String safeName = fileName ?? 'file';
          finalDestPath = p.join(destFolder, safeName);
          int counter = 1;
          while (await File(finalDestPath!).exists()) {
            final ext = p.extension(safeName);
            final name = p.basenameWithoutExtension(safeName);
            finalDestPath = p.join(destFolder, '$name ($counter)$ext');
            counter++;
          }

          tempFile = File('$finalDestPath.part');
          fileSink = tempFile.openWrite();

          _emitStatus('receiving', 'Recibiendo $fileName');

          socket.writeln(jsonEncode({
            'type': 'transfer_response',
            'payload': {'accepted': true, 'reason': ''}
          }));
          await socket.flush();
        } else if (type == 'chunk') {
          if (payload['transferId'] != transferId) continue;
          final data = base64Decode(payload['dataBase64']);
          fileSink?.add(data);
          hashInput.add(data);
          receivedBytes += data.length;
          _emitProgress(fileName ?? '', receivedBytes, totalSize);
        } else if (type == 'transfer_complete') {
          if (payload['transferId'] != transferId) continue;
          await fileSink?.flush();
          await fileSink?.close();
          fileSink = null;
          hashInput.close();

          final expectedHash = payload['sha256'];
          final actualHash = fileDigest.toString();

          if (expectedHash == actualHash) {
            if (tempFile != null && finalDestPath != null) {
              await tempFile.rename(finalDestPath);
            }
            socket.writeln(jsonEncode({
              'type': 'transfer_verified',
              'payload': {'ok': true, 'sha256': actualHash, 'message': ''}
            }));
            await socket.flush();
            _emitStatus('received', 'Archivo recibido con éxito');
            _progressController.add({'type': 'progress', 'fileName': fileName, 'percent': 1.0});
          } else {
            if (tempFile != null && await tempFile.exists()) {
              await tempFile.delete();
            }
            socket.writeln(jsonEncode({
              'type': 'transfer_verified',
              'payload': {'ok': false, 'sha256': actualHash, 'message': 'Hash mismatch'}
            }));
            await socket.flush();
            _emitStatus('error', 'Error de integridad');
          }
          socket.close();
          break;
        }
      }
    } catch (e) {
      _emitStatus('error', e.toString());
      try {
        socket.writeln(jsonEncode({
          'type': 'transfer_verified',
          'payload': {'ok': false, 'sha256': '', 'message': e.toString()}
        }));
        await socket.flush();
      } catch (_) {}
      socket.close();
    } finally {
      await fileSink?.close();
      if (tempFile != null && await tempFile.exists() && receivedBytes < totalSize) {
        await tempFile.delete();
      }
    }
  }

  Future<bool> sendFile(File file) async {
    if (targetIp == null || targetIp!.isEmpty) {
      _emitStatus('error', 'No IP');
      return false;
    }

    _emitStatus('sending', 'Conectando...');
    Socket? socket;
    try {
      socket = await Socket.connect(targetIp, 5050);
      final transferId = const Uuid().v4();
      final stat = await file.stat();
      final fileName = p.basename(file.path);
      final size = stat.size;

      final f = file.openSync();
      Digest? fileDigest;
      var hashIn = sha256.startChunkedConversion(ChunkedConversionSink<Digest>.withCallback((accumulated) {
        fileDigest = accumulated.first;
      }));
      int readSize = 0;
      final chunkSize = 65536;
      f.setPositionSync(0);
      while (readSize < size) {
        final data = f.readSync(chunkSize);
        hashIn.add(data);
        readSize += data.length;
      }
      hashIn.close();
      final sha256Str = fileDigest.toString();

      socket.writeln(jsonEncode({
        'type': 'transfer_request',
        'payload': {
          'transferId': transferId,
          'fileName': fileName,
          'originalExtension': p.extension(file.path),
          'mimeType': 'application/octet-stream',
          'size': size,
          'sha256': sha256Str,
          'lastModified': stat.modified.toIso8601String(),
          'saveAsSuggestedName': fileName,
        }
      }));

      final completer = Completer<bool>();
      socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
        final msg = jsonDecode(line);
        final type = msg['type'];
        final payload = msg['payload'];

        if (type == 'transfer_response') {
          if (payload['accepted'] == true) {
            int sentBytes = 0;
            int index = 0;
            f.setPositionSync(0);
            while (sentBytes < size) {
              final chunk = f.readSync(chunkSize);
              final base64Data = base64Encode(chunk);
              socket!.writeln(jsonEncode({
                'type': 'chunk',
                'payload': {
                  'transferId': transferId,
                  'index': index++,
                  'dataBase64': base64Data
                }
              }));
              sentBytes += chunk.length;
              _emitProgress(fileName, sentBytes, size);
            }
            f.closeSync();

            socket!.writeln(jsonEncode({
              'type': 'transfer_complete',
              'payload': {
                'transferId': transferId,
                'sha256': sha256Str,
              }
            }));
          } else {
            f.closeSync();
            _emitStatus('error', payload['reason']);
            socket!.close();
            completer.complete(false);
          }
        } else if (type == 'transfer_verified') {
          bool success = false;
          if (payload['ok'] == true) {
            _emitStatus('done', 'Archivo enviado');
            success = true;
          } else {
            _emitStatus('error', payload['message']);
          }
          socket!.close();
          completer.complete(success);
        }
      }, onDone: () {
        if (!completer.isCompleted) completer.complete(false);
      });

      return await completer.future;

    } catch (e) {
      _emitStatus('error', e.toString());
      socket?.close();
      return false;
    }
  }
}
