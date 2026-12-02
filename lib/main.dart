import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AiVideoStudioApp());
}

class AiVideoStudioApp extends StatelessWidget {
  const AiVideoStudioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'استوديو الفيديو الذكي',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF7C4DFF),
        scaffoldBackgroundColor: const Color(0xFF0C0F17),
        cardColor: const Color(0xFF151A26),
      ),
      home: const VideoGeneratorScreen(),
    );
  }
}

class VideoGeneratorScreen extends StatefulWidget {
  const VideoGeneratorScreen({super.key});

  @override
  State<VideoGeneratorScreen> createState() => _VideoGeneratorScreenState();
}

class _VideoGeneratorScreenState extends State<VideoGeneratorScreen> {
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _promptController = TextEditingController();
  final TextEditingController _customDurationController = TextEditingController();

  final ImagePicker _picker = ImagePicker();
  File? _selectedImage;

  int _selectedDurationSec = 5;
  bool _useCustomDuration = false;
  bool _isSubmitting = false;
  bool _obscureKey = true;
  bool _isOnline = true;
  String? _statusMessage;
  String? _lastResponseBody;

  StreamSubscription<List<ConnectivityResult>>? _connSub;

  @override
  void initState() {
    super.initState();
    _loadSavedConfig();
    _initConnectivity();
  }

  Future<void> _initConnectivity() async {
    try {
      final res = await Connectivity().checkConnectivity();
      _setOnline(res);
      _connSub = Connectivity().onConnectivityChanged.listen(_setOnline);
    } catch (_) {
      if (mounted) setState(() => _isOnline = true);
    }
  }

  void _setOnline(List<ConnectivityResult> results) {
    final online = results.any((r) => r != ConnectivityResult.none);
    if (mounted && _isOnline != online) {
      setState(() => _isOnline = online);
    }
  }

  Future<void> _loadSavedConfig() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _baseUrlController.text = prefs.getString('base_url') ?? '';
      _apiKeyController.text = prefs.getString('api_key') ?? '';
      _modelController.text = prefs.getString('model_name') ?? '';
      _selectedDurationSec = prefs.getInt('duration_sec') ?? 5;
      _useCustomDuration = prefs.getBool('use_custom_duration') ?? false;
      final customVal = prefs.getInt('custom_duration_sec');
      if (customVal != null) {
        _customDurationController.text = customVal.toString();
      }
    });
  }

  Future<void> _saveConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('base_url', _baseUrlController.text.trim());
    await prefs.setString('api_key', _apiKeyController.text.trim());
    await prefs.setString('model_name', _modelController.text.trim());
    await prefs.setInt('duration_sec', _effectiveDurationSeconds());
    await prefs.setBool('use_custom_duration', _useCustomDuration);
    final parsedCustom = int.tryParse(_customDurationController.text.trim());
    if (parsedCustom != null && parsedCustom > 0) {
      await prefs.setInt('custom_duration_sec', parsedCustom);
    }
  }

  int _effectiveDurationSeconds() {
    if (_useCustomDuration) {
      final parsed = int.tryParse(_customDurationController.text.trim());
      if (parsed != null && parsed > 0) return parsed;
    }
    return _selectedDurationSec;
  }

  Future<void> _pickImage() async {
    try {
      final XFile? file = await _picker.pickImage(source: ImageSource.gallery);
      if (file != null && mounted) {
        setState(() {
          _selectedImage = File(file.path);
          _statusMessage = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusMessage = 'تعذر اختيار الصورة: $e');
      }
    }
  }

  void _clearImage() {
    setState(() => _selectedImage = null);
  }

  Uri? _buildEndpointUri(String rawBase) {
    var clean = rawBase.trim();
    if (clean.isEmpty) return null;
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'https://$clean';
    }
    if (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    final uri = Uri.tryParse(clean);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.path.isEmpty || uri.path == '/') {
      return Uri.parse('$clean/v1/videos/generations');
    }
    return uri;
  }

  Future<void> _generateVideo() async {
    if (!_isOnline) {
      setState(() {
        _statusMessage = 'لا يوجد اتصال بالإنترنت. يرجى التحقق من الشبكة والمحاولة.';
      });
      return;
    }

    final endpoint = _buildEndpointUri(_baseUrlController.text);
    final apiKey = _apiKeyController.text.trim();
    final model = _modelController.text.trim();
    final prompt = _promptController.text.trim();
    final durationSec = _effectiveDurationSeconds();

    if (endpoint == null) {
      setState(() => _statusMessage = 'يرجى إدخال Base URL صحيح.');
      return;
    }
    if (apiKey.isEmpty) {
      setState(() => _statusMessage = 'يرجى إدخال API Key.');
      return;
    }
    if (model.isEmpty) {
      setState(() => _statusMessage = 'يرجى إدخال اسم الموديل (Model).');
      return;
    }
    if (prompt.isEmpty && _selectedImage == null) {
      setState(() => _statusMessage = 'يرجى كتابة وصف للفيديو أو اختيار صورة لتحريكها.');
      return;
    }
    if (durationSec <= 0 || durationSec > 600) {
      setState(() => _statusMessage = 'يرجى اختيار مدة صحيحة بين 1 و 600 ثانية.');
      return;
    }

    await _saveConfig();

    setState(() {
      _isSubmitting = true;
      _statusMessage = 'جاري إرسال طلب إنشاء الفيديو...';
      _lastResponseBody = null;
    });

    try {
      String? imageBase64;
      if (_selectedImage != null) {
        final bytes = await _selectedImage!.readAsBytes();
        imageBase64 = base64Encode(bytes);
      }

      final payload = <String, dynamic>{
        'model': model,
        'prompt': prompt,
        'duration': durationSec,
        if (imageBase64 != null) 'image_base64': imageBase64,
      };

      final response = await http
          .post(
            endpoint,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
              'x-api-key': apiKey,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 60));

      if (!mounted) return;

      if (response.statusCode >= 200 && response.statusCode < 300) {
        setState(() {
          _statusMessage = 'تم إرسال الطلب بنجاح (${response.statusCode}).';
          _lastResponseBody = response.body;
        });
      } else {
        setState(() {
          _statusMessage = 'فشل الطلب (رمز الحالة ${response.statusCode}).';
          _lastResponseBody = response.body;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() => _statusMessage = 'انتهت مهلة الاتصال بالخادم.');
      }
    } on SocketException {
      if (mounted) {
        setState(() => _statusMessage = 'تعذر الوصول إلى الخادم. تأكد من Base URL والإنترنت.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _statusMessage = 'حدث خطأ غير متوقع: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _promptController.dispose();
    _customDurationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeDuration = _effectiveDurationSeconds();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('استوديو الفيديو الذكي'),
          centerTitle: true,
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Icon(
                _isOnline ? Icons.wifi : Icons.wifi_off,
                color: _isOnline ? Colors.greenAccent : Colors.orangeAccent,
              ),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!_isOnline)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orangeAccent),
                ),
                child: const Text(
                  'أنت غير متصل بالإنترنت حاليًا. يمكنك تعديل الإعدادات وحفظها، لكن الإرسال يتطلب اتصالًا بالشبكة.',
                  style: TextStyle(color: Colors.orangeAccent, fontSize: 13),
                ),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'إعدادات المزود والموديل',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _baseUrlController,
                      keyboardType: TextInputType.url,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'Base URL',
                        hintText: 'https://api.example.com/v1/videos/generations',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _apiKeyController,
                      obscureText: _obscureKey,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: 'API Key',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(_obscureKey ? Icons.visibility : Icons.visibility_off),
                          onPressed: () => setState(() => _obscureKey = !_obscureKey),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _modelController,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'اسم الموديل (Model)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'الوصف والصورة ومدة الفيديو',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _promptController,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'اكتب وصف الفيديو المطلوب',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _pickImage,
                          icon: const Icon(Icons.image),
                          label: const Text('اختيار صورة لتحريكها'),
                        ),
                        if (_selectedImage != null) ...[
                          const SizedBox(width: 8),
                          TextButton.icon(
                            onPressed: _clearImage,
                            icon: const Icon(Icons.close, color: Colors.redAccent),
                            label: const Text('إزالة', style: TextStyle(color: Colors.redAccent)),
                          ),
                        ],
                      ],
                    ),
                    if (_selectedImage != null) ...[
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.file(
                          _selectedImage!,
                          height: 170,
                          width: double.infinity,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text('مدة الفيديو: $activeDuration ثانية'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [5, 10, 15, 30, 60].map((sec) {
                        final selected = !_useCustomDuration && _selectedDurationSec == sec;
                        return ChoiceChip(
                          label: Text('$sec ث'),
                          selected: selected,
                          onSelected: (_) {
                            setState(() {
                              _useCustomDuration = false;
                              _selectedDurationSec = sec;
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Checkbox(
                          value: _useCustomDuration,
                          onChanged: (v) {
                            setState(() => _useCustomDuration = v ?? false);
                          },
                        ),
                        const Text('مدة مخصصة بالثواني'),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _customDurationController,
                            enabled: _useCustomDuration,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              hintText: 'مثال: 20',
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (_) {
                              if (_useCustomDuration) setState(() {});
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isSubmitting ? null : _generateVideo,
                        icon: _isSubmitting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.movie_creation),
                        label: Text(_isSubmitting ? 'جاري التنفيذ...' : 'إنشاء الفيديو'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _statusMessage!,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      if (_lastResponseBody != null && _lastResponseBody!.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        SelectableText(
                          _lastResponseBody!,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(fontSize: 12, color: Colors.white70),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
