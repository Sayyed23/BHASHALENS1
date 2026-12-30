import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:bhashalens_app/models/language_pair.dart';
import 'package:bhashalens_app/models/translation_result.dart';
import 'package:bhashalens_app/models/translation_history_entry.dart';
import 'package:bhashalens_app/services/text_analysis_pipeline.dart';
import 'translation_engine.dart';

/// TensorFlow Lite-based translation engine using quantized NLLB models
/// Supports offline bidirectional translation for Hindi, Marathi, and English
class TFLiteTranslationEngine implements TranslationEngine {
  // Singleton pattern
  static final TFLiteTranslationEngine _instance =
      TFLiteTranslationEngine._internal();

  factory TFLiteTranslationEngine() => _instance;

  TFLiteTranslationEngine._internal();

  // Model registry: maps language pair keys to model file paths
  final Map<String, String> _modelRegistry = {};

  // Loaded models cache: maps language pair keys to Interpreter instances
  final Map<String, Interpreter> _loadedModels = {};

  // Vocabulary maps for tokenization
  final Map<String, Map<String, int>> _vocabMaps = {};

  final TextAnalysisPipeline _analysisPipeline = TextAnalysisPipeline();

  static const int _defaultMaxSeqLen = 64;
  int _lastUnknownTokenCount = 0;
  double _lastUnknownTokenRatio = 0.0;

  /// Unknown-token count from the most recent [detokenize] call.
  int get lastUnknownTokenCount => _lastUnknownTokenCount;

  /// Fraction of non-control output tokens that were `<unk>` in the most recent [detokenize] call.
  double get lastUnknownTokenRatio => _lastUnknownTokenRatio;

  // Supported language pairs (bidirectional)
  static const List<LanguagePair> _supportedPairs = [
    LanguagePair(source: Language.hindi, target: Language.english),
    LanguagePair(source: Language.english, target: Language.hindi),
    LanguagePair(source: Language.marathi, target: Language.english),
    LanguagePair(source: Language.english, target: Language.marathi),
    LanguagePair(source: Language.hindi, target: Language.marathi),
    LanguagePair(source: Language.marathi, target: Language.hindi),
  ];

  @override
  Future<void> initialize(LanguagePair languagePair) async {
    try {
      debugPrint('Initializing TFLite engine for ${languagePair.key}');

      // Check if model is already loaded
      if (_loadedModels.containsKey(languagePair.key)) {
        debugPrint('Model already loaded for ${languagePair.key}');
        return;
      }

      // Get model path
      final modelPath = await _getModelPath(languagePair);
      if (modelPath == null) {
        throw Exception('Model not found for ${languagePair.key}');
      }

      // Load vocabulary
      await _loadVocabulary(languagePair);

      final options = InterpreterOptions()..threads = 2;
      final Interpreter interpreter = modelPath.startsWith('assets/')
          ? await Interpreter.fromAsset(modelPath, options: options)
          : Interpreter.fromFile(File(modelPath), options: options);

      _loadedModels[languagePair.key] = interpreter;

      debugPrint('Successfully initialized TFLite model for ${languagePair.key}');
    } catch (e) {
      debugPrint('Error initializing TFLite engine: $e');
      rethrow;
    }
  }

  @override
  Future<TranslationResult> translate({
    required String text,
    required Language sourceLang,
    required Language targetLang,
  }) async {
    final startTime = DateTime.now();

    try {
      final languagePair = LanguagePair(
        source: sourceLang,
        target: targetLang,
      );

      // Check if model is available
      if (!await isLanguagePairAvailable(languagePair)) {
        throw Exception('Model not available for ${languagePair.key}');
      }

      // Ensure model is loaded
      if (!_loadedModels.containsKey(languagePair.key)) {
        await initialize(languagePair);
      }

      // Perform translation
      final translatedText = await _performTranslation(
        text: text,
        languagePair: languagePair,
      );

      final processingTime = DateTime.now().difference(startTime);
      final confidence = _analysisPipeline.calibrateConfidence(
        sourceText: text,
        translatedText: translatedText,
        sourceLang: sourceLang.code,
        targetLang: targetLang.code,
        backendPrior: 0.80,
      );

      return TranslationResult(
        translatedText: translatedText,
        confidence: confidence,
        processingTimeMs: processingTime.inMilliseconds,
        backend: ProcessingBackend.mlKit,
        success: true,
      );
    } catch (e) {
      final processingTime = DateTime.now().difference(startTime);
      debugPrint('Translation error: $e');

      return TranslationResult.failure(
        error: e.toString(),
        backend: ProcessingBackend.mlKit,
        processingTimeMs: processingTime.inMilliseconds,
      );
    }
  }

  @override
  Future<bool> isLanguagePairAvailable(LanguagePair pair) async {
    try {
      // Check if pair is supported
      if (!_supportedPairs.any((p) => p.key == pair.key)) {
        return false;
      }

      // Check if model file exists
      final modelPath = await _getModelPath(pair);
      if (modelPath == null) {
        return false;
      }

      if (modelPath.startsWith('assets/')) {
        return true;
      }

      final file = File(modelPath);
      return await file.exists();
    } catch (e) {
      debugPrint('Error checking language pair availability: $e');
      return false;
    }
  }

  @override
  List<LanguagePair> getSupportedLanguagePairs() {
    return List.unmodifiable(_supportedPairs);
  }

  @override
  void release() {
    try {
      for (final entry in _loadedModels.entries) {
        entry.value.close();
        debugPrint('Closed TFLite interpreter: ${entry.key}');
      }

      _loadedModels.clear();
      _vocabMaps.clear();

      debugPrint('Released all TFLite translation models');
    } catch (e) {
      debugPrint('Error releasing models: $e');
    }
  }

  @override
  Future<int> getModelSize(LanguagePair pair) async {
    try {
      final modelPath = await _getModelPath(pair);
      if (modelPath == null) {
        return 0;
      }

      final file = File(modelPath);
      if (!await file.exists()) {
        return 0;
      }

      return await file.length();
    } catch (e) {
      debugPrint('Error getting model size: $e');
      return 0;
    }
  }

  @override
  bool isModelLoaded(LanguagePair pair) {
    return _loadedModels.containsKey(pair.key);
  }

  // Private helper methods

  /// Get the file path for a language pair model
  Future<String?> _getModelPath(LanguagePair pair) async {
    try {
      // Check if already in registry
      if (_modelRegistry.containsKey(pair.key)) {
        return _modelRegistry[pair.key];
      }

      // Get app documents directory
      final appDir = await getApplicationDocumentsDirectory();
      final modelsDir = Directory('${appDir.path}/language_packs');

      // Model file path
      final modelPath =
          '${modelsDir.path}/${pair.key}/translation_model.tflite';

      // Check if model exists
      final file = File(modelPath);
      if (await file.exists()) {
        _modelRegistry[pair.key] = modelPath;
        return modelPath;
      }

      // Try to load from assets (for bundled models)
      try {
        final assetPath = 'assets/models/${pair.key}/translation_model.tflite';
        await rootBundle.load(assetPath);
        _modelRegistry[pair.key] = assetPath;
        return assetPath;
      } catch (e) {
        debugPrint('Model not found in assets: $e');
      }

      return null;
    } catch (e) {
      debugPrint('Error getting model path: $e');
      return null;
    }
  }

  /// Load vocabulary for tokenization
  Future<void> _loadVocabulary(LanguagePair pair) async {
    try {
      if (_vocabMaps.containsKey(pair.key)) {
        return;
      }

      // Get vocabulary file path
      final appDir = await getApplicationDocumentsDirectory();
      final vocabPath = '${appDir.path}/language_packs/${pair.key}/vocab.txt';

      final file = File(vocabPath);
      if (!await file.exists()) {
        // Try to load from assets
        try {
          final assetPath = 'assets/models/${pair.key}/vocab.txt';
          final vocabContent = await rootBundle.loadString(assetPath);
          _parseVocabulary(pair.key, vocabContent);
          return;
        } catch (e) {
          debugPrint('Vocabulary not found in assets: $e');
          throw Exception('Vocabulary file not found for ${pair.key}');
        }
      }

      final vocabContent = await file.readAsString();
      _parseVocabulary(pair.key, vocabContent);
    } catch (e) {
      debugPrint('Error loading vocabulary: $e');
      rethrow;
    }
  }

  /// Parse vocabulary file content
  void _parseVocabulary(String pairKey, String content) {
    final vocab = <String, int>{};
    final lines = content.split('\n');

    for (var i = 0; i < lines.length; i++) {
      final token = lines[i].trim();
      if (token.isNotEmpty) {
        vocab[token] = i;
      }
    }

    _vocabMaps[pairKey] = vocab;
    debugPrint('Loaded vocabulary for $pairKey: ${vocab.length} tokens');
  }

  /// Perform the actual translation using TFLite Interpreter
  Future<String> _performTranslation({
    required String text,
    required LanguagePair languagePair,
  }) async {
    try {
      final interpreter = _loadedModels[languagePair.key];
      if (interpreter == null) {
        throw Exception('Interpreter not initialized for ${languagePair.key}');
      }

      final inputShape = interpreter.getInputTensor(0).shape;
      final outputShape = interpreter.getOutputTensor(0).shape;
      final seqLen = inputShape.length > 1 ? inputShape[1] : _defaultMaxSeqLen;

      final inputIds = tokenize(text, languagePair.key, maxLen: seqLen);
      final inputTensor = [inputIds];

      final outSeqLen =
          outputShape.length > 1 ? outputShape[1] : _defaultMaxSeqLen;
      final List<int> outputTokenIds;

      if (outputShape.length == 3) {
        // Logits tensor: [1, outSeqLen, vocabSize] -> greedy argmax decoding
        final vocabSize = outputShape[2];
        final outputBuffer = List.generate(
          1,
          (_) => List.generate(outSeqLen, (_) => List<double>.filled(vocabSize, 0.0)),
        );
        interpreter.run(inputTensor, outputBuffer);
        outputTokenIds = decodeLogitsGreedy(outputBuffer[0]);
      } else {
        // Token ID tensor: [1, outSeqLen]
        final outputBuffer = List.generate(1, (_) => List<int>.filled(outSeqLen, 0));
        interpreter.run(inputTensor, outputBuffer);
        outputTokenIds = outputBuffer[0];
      }

      return detokenize(outputTokenIds, languagePair.key);
    } catch (e) {
      debugPrint('Error performing translation: $e');
      rethrow;
    }
  }

  /// Load vocabulary directly from string content (useful for tests).
  @visibleForTesting
  void loadVocabularyFromString(String pairKey, String content) {
    _parseVocabulary(pairKey, content);
  }

  /// Greedy argmax decoding over sequence logits [seqLen][vocabSize].
  @visibleForTesting
  List<int> decodeLogitsGreedy(List<List<double>> logits) {
    final tokenIds = <int>[];
    for (final stepLogits in logits) {
      if (stepLogits.isEmpty) continue;
      var bestIdx = 0;
      var bestVal = stepLogits[0];
      for (var i = 1; i < stepLogits.length; i++) {
        if (stepLogits[i] > bestVal) {
          bestVal = stepLogits[i];
          bestIdx = i;
        }
      }
      tokenIds.add(bestIdx);
    }
    return tokenIds;
  }

  /// Tokenize text using vocabulary with BOS/EOS and fixed-length padding.
  @visibleForTesting
  List<int> tokenize(String text, String pairKey, {int? maxLen}) {
    final vocab = _vocabMaps[pairKey];
    if (vocab == null) {
      throw Exception('Vocabulary not loaded for $pairKey');
    }

    final padId = vocab['<pad>'] ?? 0;
    final unkId = vocab['<unk>'] ?? 1;
    final bosId = vocab['<bos>'] ?? vocab['<s>'];
    final eosId = vocab['<eos>'] ?? vocab['</s>'];

    final tokens = <int>[];
    if (bosId != null) tokens.add(bosId);

    final words = _analysisPipeline.tokenizeWords(text);
    for (final word in words) {
      tokens.add(vocab[word] ?? unkId);
    }

    if (eosId != null) tokens.add(eosId);

    if (maxLen == null) return tokens;
    if (tokens.length > maxLen) {
      final truncated = tokens.sublist(0, maxLen);
      if (eosId != null && maxLen > 0) {
        truncated[maxLen - 1] = eosId;
      }
      return truncated;
    }
    while (tokens.length < maxLen) {
      tokens.add(padId);
    }
    return List<int>.generate(math.max(0, maxLen), (i) => tokens[i]);
  }

  /// Detokenize output tokens to text, stopping at EOS and omitting control and `<unk>` tokens.
  @visibleForTesting
  String detokenize(List<int> tokens, String pairKey) {
    final vocab = _vocabMaps[pairKey];
    if (vocab == null) {
      throw Exception('Vocabulary not loaded for $pairKey');
    }

    final reverseVocab = vocab.map((k, v) => MapEntry(v, k));
    const controlTokens = {'<pad>', '<bos>', '<s>', '<eos>', '</s>'};

    final words = <String>[];
    var unknownCount = 0;
    var nonControlCount = 0;

    for (final tokenId in tokens) {
      final word = reverseVocab[tokenId];
      if (word == '<eos>' || word == '</s>') break;
      if (word != null && controlTokens.contains(word)) continue;

      nonControlCount++;
      if (word == null || word == '<unk>') {
        unknownCount++;
        continue;
      }
      words.add(word);
    }

    _lastUnknownTokenCount = unknownCount;
    _lastUnknownTokenRatio =
        nonControlCount > 0 ? unknownCount / nonControlCount : 0.0;

    return words.join(' ');
  }
}
