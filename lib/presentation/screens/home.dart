import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wiflux/services/transfer_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TransferService _transferService = TransferService();
  final TextEditingController _ipController = TextEditingController();
  
  String _status = 'Listo';
  double _progress = 0.0;
  String _fileName = '';
  String _localIp = 'Obteniendo...';
  List<PlatformFile> _selectedFiles = [];

  @override
  void initState() {
    super.initState();
    _requestPermissions();
    _clearCache();
    _transferService.onRequestDestination = (fileName) async {
      return await FilePicker.getDirectoryPath(dialogTitle: 'Recibiendo: $fileName. Selecciona dónde guardar.');
    };
    _initPrefs();
    _fetchLocalIp();
    _transferService.progressStream.listen((event) {
      if (!mounted) return;
      setState(() {
        if (event['type'] == 'status') {
          _status = event['message'];
          final stage = event['stage'];
          if (stage == 'done' || stage == 'received' || stage == 'error') {
            Future.delayed(const Duration(seconds: 3), () {
              if (mounted) {
                setState(() {
                  _progress = 0.0;
                  _fileName = '';
                });
              }
            });
          }
        } else if (event['type'] == 'progress') {
          _fileName = event['fileName'];
          _progress = event['percent'];
        }
      });
    });
  }

  Future<void> _requestPermissions() async {
    if (Platform.isAndroid) {
      await [
        Permission.storage,
        Permission.manageExternalStorage,
      ].request();
    }
  }

  Future<void> _clearCache() async {
    try {
      await FilePicker.clearTemporaryFiles();
    } catch (_) {}
  }

  Future<void> _fetchLocalIp() async {
    try {
      for (var interface in await NetworkInterface.list()) {
        for (var addr in interface.addresses) {
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            if (mounted) {
              setState(() {
                _localIp = addr.address;
              });
            }
            return;
          }
        }
      }
    } catch (_) {}
    if (mounted) {
      setState(() {
        _localIp = 'Desconocida';
      });
    }
  }

  Future<void> _initPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final ip = prefs.getString('target_ip') ?? '';
    
    _ipController.text = ip;
    _transferService.targetIp = ip;

    _restartService();
  }

  Future<void> _saveIp(String ip) async {
    String cleanIp = ip.split(':').first.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('target_ip', cleanIp);
    _transferService.targetIp = cleanIp;
    _restartService();
  }

  Future<void> _restartService() async {
    await _transferService.startServer();
    setState(() {
      _status = 'Servicio reiniciado. Escuchando...';
    });
  }

  Future<void> _pickFiles() async {
    FilePickerResult? result = await FilePicker.pickFiles(allowMultiple: true);
    if (result != null) {
      setState(() {
        _selectedFiles = result.files;
      });
    }
  }

  Future<void> _sendFiles() async {
    if (_transferService.targetIp == null || _transferService.targetIp!.isEmpty) {
      setState(() => _status = 'Guarda una IP primero');
      return;
    }
    if (_selectedFiles.isEmpty) {
      setState(() => _status = 'Selecciona al menos un archivo primero');
      return;
    }
    
    bool allSuccess = true;
    for (var platformFile in _selectedFiles) {
      if (platformFile.path != null) {
        File file = File(platformFile.path!);
        bool success = await _transferService.sendFile(file);
        if (!success) allSuccess = false;
      }
    }

    _clearCache();

    if (mounted && allSuccess) {
      setState(() {
        _selectedFiles.clear();
      });
    }
  }

  @override
  void dispose() {
    _transferService.stopServer();
    _ipController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        title: const Text('WiFlux', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF2E7D32),
        elevation: 0,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  elevation: 4,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Enviar Archivos', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF2E7D32))),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _ipController,
                          decoration: const InputDecoration(
                            labelText: 'IP del receptor',
                            border: OutlineInputBorder(),
                            focusedBorder: OutlineInputBorder(
                              borderSide: BorderSide(color: Color(0xFF2E7D32), width: 2),
                            ),
                          ),
                          onSubmitted: _saveIp,
                        ),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF2E7D32),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: () {
                            _saveIp(_ipController.text);
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('IP Guardada correctamente')));
                          },
                          child: const Text('Guardar IP'),
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            side: const BorderSide(color: Color(0xFF37474F)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: _pickFiles,
                          child: const Text('Seleccionar Archivos', style: TextStyle(color: Color(0xFF37474F))),
                        ),
                        if (_selectedFiles.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text('${_selectedFiles.length} archivo(s) seleccionado(s)', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
                        ],
                        const SizedBox(height: 16),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF37474F),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: _sendFiles,
                          child: const Text('Enviar Archivos'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Card(
                  elevation: 4,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Recibir Archivos', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF2E7D32))),
                        const SizedBox(height: 8),
                        Text(
                          'Tu IP: $_localIp  |  Puerto: 5050\n(Ambos dispositivos deben estar en el mismo WiFi)',
                          style: const TextStyle(color: Colors.black54, fontWeight: FontWeight.w600),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'Cuando alguien te envíe un archivo, aparecerá una ventana pidiéndote elegir dónde guardarlo.',
                          style: TextStyle(color: Colors.black87),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 32),
                Text(
                  _status,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Color(0xFF37474F)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                if (_progress > 0 && _progress < 1) ...[
                  Text(_fileName, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: _progress,
                    backgroundColor: Colors.grey[300],
                    valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF2E7D32)),
                  ),
                ]
              ],
            ),
          ),
        ),
      ),
    );
  }
}