import 'package:flutter/material.dart';
import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:whisper_ggml/whisper_ggml.dart';

void main() => runApp(MaterialApp(
      title: '한국어 번역기',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF1F5F8B)),
      home: const Home(),
    ));

const names = {'ko': '한국어', 'en': '영어', 'ja': '일본어', 'zh': '중국어', 'vi': '베트남어', 'th': '태국어', 'es': '스페인어', 'fr': '프랑스어', 'de': '독일어', 'ru': '러시아어'};
String label(TranslateLanguage l) => names[l.bcpCode] ?? l.name;

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  static const _model = WhisperModel.base; // 더 정확하게: WhisperModel.small
  final _whisper = WhisperController();
  final _recorder = AudioRecorder();
  final _identifier = LanguageIdentifier(confidenceThreshold: 0.3);
  final _models = OnDeviceTranslatorModelManager();
  final _input = TextEditingController();

  TranslateLanguage? _extra; // 추가로 받을 언어
  String _output = '', _status = '처음에는 인터넷을 켜고 ↓ 버튼을 눌러주세요';
  bool _recording = false, _busy = false;

  Future<void> _run(String message, Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _status = message;
    });
    try {
      await job();
      if (_status == message) _status = '';
    } catch (e) {
      _status = '문제가 생겼어요: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _download() => _run('언어 파일 받는 중 (몇 분 걸릴 수 있어요)', () async {
        await _whisper.downloadModel(_model);
        for (final code in {'ko', 'en', 'ja', 'zh', 'fr', 'es', if (_extra != null) _extra!.bcpCode}) {
          if (await _models.isModelDownloaded(code)) continue;
          if (!await _models.downloadModel(code, isWifiRequired: false)) {
            throw '${names[code] ?? code} 다운로드 실패';
          }
        }
        _status = '준비 완료! 이제 오프라인에서 쓸 수 있어요';
      });

  // 외국어를 한국어로 번역
  Future<void> _translate() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _output = '';
    final code = (await _identifier.identifyLanguage(text)).split('-').first;
    final source = BCP47Code.fromRawValue(code);
    if (source == null) {
      _status = '언어를 알아내지 못했어요. 조금 더 길게 말해 주세요';
      return;
    }
    if (source == TranslateLanguage.korean) {
      _status = '이미 한국어예요';
      return;
    }
    const target = TranslateLanguage.korean;
    for (final l in [source, target]) {
      if (!await _models.isModelDownloaded(l.bcpCode)) {
        _status = '${label(l)} 파일이 없어요. ↓ 버튼으로 받아주세요 (추가 언어는 목록에서 먼저 선택)';
        return;
      }
    }
    final translator = OnDeviceTranslator(sourceLanguage: source, targetLanguage: target);
    try {
      _output = await translator.translateText(text);
    } finally {
      await translator.close();
    }
  }

  Future<void> _toggleMic() async {
    if (!_recording) {
      await _run('녹음 준비 중', () async {
        if (!await _recorder.hasPermission()) {
          _status = '설정에서 마이크 권한을 허용해 주세요';
          return;
        }
        final dir = await getTemporaryDirectory();
        await _recorder.start(
          const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
          path: '${dir.path}/voice.wav',
        );
        _recording = true;
        _input.clear();
        _output = '';
        _status = '듣고 있어요. 끝나면 ■ 버튼을 누르세요';
      });
      return;
    }
    final path = await _recorder.stop();
    setState(() => _recording = false);
    if (path == null) return;
    await _run('듣고 번역하는 중', () async {
      final result = await _whisper.transcribe(model: _model, audioPath: path, lang: 'auto');
      if (result == null) throw '음성 인식 실패 (↓ 버튼으로 파일을 받았는지 확인해 주세요)';
      // [BLANK_AUDIO], (음악) 같은 소음 표시는 지워요
      _input.text = result.transcription.text.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)'), '').trim();
      if (_input.text.isEmpty) {
        _status = '말소리를 못 들었어요. 다시 시도해 주세요';
        return;
      }
      await _translate();
    });
  }

  @override
  void dispose() {
    _recorder.dispose();
    _identifier.close();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('한국어 번역기'), actions: [
        IconButton(onPressed: _busy || _recording ? null : _download, icon: const Icon(Icons.download), tooltip: '언어 파일 받기'),
      ]),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButton<TranslateLanguage>(
              isExpanded: true,
              value: _extra,
              hint: const Text('다른 언어 추가 (고른 뒤 ↓ 버튼)'),
              items: [
                for (final l in TranslateLanguage.values)
                  if (!['ko', 'en', 'ja', 'zh', 'fr', 'es'].contains(l.bcpCode)) DropdownMenuItem(value: l, child: Text(label(l))),
              ],
              onChanged: (l) => setState(() => _extra = l),
            ),
            TextField(
              controller: _input,
              maxLines: 3,
              decoration: const InputDecoration(hintText: '마이크를 누르고 외국어를 들려주거나 입력하세요'),
            ),
            TextButton(
              onPressed: _busy || _recording ? null : () => _run('번역하는 중', _translate),
              child: const Text('번역하기'),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(16),
                color: colors.primaryContainer,
                child: SingleChildScrollView(
                  child: SelectableText(_output, style: const TextStyle(fontSize: 28)),
                ),
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            Padding(padding: const EdgeInsets.all(8), child: Text(_status, textAlign: TextAlign.center)),
            Center(
              child: FloatingActionButton.large(
                onPressed: _busy ? null : _toggleMic,
                backgroundColor: _recording ? colors.error : null,
                child: Icon(_recording ? Icons.stop : Icons.mic),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
