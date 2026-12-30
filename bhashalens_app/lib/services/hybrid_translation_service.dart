import 'dart:convert';
import 'package:bhashalens_app/models/language_pair.dart';
import 'package:bhashalens_app/models/translation_history_entry.dart';
import 'package:bhashalens_app/services/offline_explain_service.dart';
import 'package:bhashalens_app/services/smart_hybrid_router.dart';
import 'package:bhashalens_app/services/text_analysis_pipeline.dart';
import 'package:bhashalens_app/services/tflite_translation_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'ml_kit_translation_service.dart';
import 'gemini_service.dart';
import 'local_storage_service.dart';
import 'package:bhashalens_app/debug_session_log.dart';

/// Unified translation service that routes between on-device and cloud
class HybridTranslationService {
  final MlKitTranslationService _onDeviceTranslation;
  final TFLiteTranslationEngine _tfliteEngine;
  final GeminiService _onDeviceLLM;
  final LocalStorageService _localStorageService;
  final SmartHybridRouter _router;
  final TextAnalysisPipeline _analysisPipeline;
  final OfflineExplainService _offlineExplainService;
  final double _minTfliteConfidence;

  HybridTranslationService({
    required LocalStorageService localStorageService,
    MlKitTranslationService? onDeviceTranslation,
    TFLiteTranslationEngine? tfliteEngine,
    GeminiService? onDeviceLLM,
    SmartHybridRouter? router,
    TextAnalysisPipeline? analysisPipeline,
    OfflineExplainService? offlineExplainService,
    double minTfliteConfidence = 0.65,
  })  : _localStorageService = localStorageService,
        _onDeviceTranslation = onDeviceTranslation ?? MlKitTranslationService(),
        _tfliteEngine = tfliteEngine ?? TFLiteTranslationEngine(),
        _onDeviceLLM = onDeviceLLM ??
            GeminiService(localStorageService: localStorageService),
        _analysisPipeline = analysisPipeline ?? TextAnalysisPipeline(),
        _router = router ?? SmartHybridRouter(),
        _offlineExplainService =
            offlineExplainService ?? OfflineExplainService(),
        _minTfliteConfidence = minTfliteConfidence;

  /// Translate text with hybrid routing
  Future<HybridTranslationResult> translateText({
    required String sourceText,
    required String sourceLang,
    required String targetLang,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    debugPrint('HybridTranslationService: Translating text: $sourceText');
    final routingContext = await _router.createContext(
      text: sourceText,
      userPreference: userPreference,
      mode: 'translation',
    );
    final backend = await _router.routeTranslation(routingContext);
    final complexity = _analysisPipeline.assessComplexity(text: sourceText);

    debugPrint(
      'HybridTranslationService: Routed to ${backend.name} '
      '(complexity=${complexity.score.toStringAsFixed(2)}, '
      'intent=${complexity.intent.intent.name})',
    );
    final startTime = DateTime.now();
    // #region agent log
    DebugSessionLog.log(
      'hybrid_translation_service.dart:translateText',
      'backend_routed',
      data: {'backend': backend.name, 'complexity': complexity.score},
      hypothesisId: 'H3',
    );
    // #endregion

    try {
      if (backend == ProcessingBackend.gemini) {
        try {
          final geminiResult = await _onDeviceLLM.translateText(
            sourceText,
            targetLang,
            sourceLanguage: sourceLang,
          );

          final processingTime = DateTime.now().difference(startTime);
          final confidence = _analysisPipeline.calibrateConfidence(
            sourceText: sourceText,
            translatedText: geminiResult,
            sourceLang: sourceLang,
            targetLang: targetLang,
            backendPrior: 0.92,
          );

          final result = HybridTranslationResult(
            translatedText: geminiResult,
            confidence: confidence,
            backend: ProcessingBackend.gemini,
            processingTimeMs: processingTime.inMilliseconds,
            success: true,
          );

          _saveToLocalHistory(
            sourceText: sourceText,
            targetText: geminiResult,
            sourceLang: sourceLang,
            targetLang: targetLang,
            backend: 'gemini',
            category: complexity.intent.context.name,
          );

          return result;
        } catch (e) {
          debugPrint('Gemini translation failed: $e');
          // Fall back to on-device engine on mobile
        }
      }

      // On web, on-device ML Kit / TFLite is unavailable — return error
      if (kIsWeb) {
        return HybridTranslationResult(
          translatedText: '',
          confidence: 0.0,
          backend: ProcessingBackend.gemini,
          processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
          success: false,
          error: 'Translation failed. Please check your internet connection and try again.',
        );
      }

      // Try custom TFLite engine first if a local model is available for the pair
      final tfliteText = await _tryTfliteTranslation(
        sourceText: sourceText,
        sourceLang: sourceLang,
        targetLang: targetLang,
      );

      final onDeviceResult = tfliteText ??
          await _onDeviceTranslation.translate(
            text: sourceText,
            sourceLanguage: sourceLang,
            targetLanguage: targetLang,
          );

      final processingTime = DateTime.now().difference(startTime);
      final translatedText = onDeviceResult ?? '';
      final confidence = _analysisPipeline.calibrateConfidence(
        sourceText: sourceText,
        translatedText: translatedText,
        sourceLang: sourceLang,
        targetLang: targetLang,
        backendPrior: tfliteText != null ? 0.80 : 0.84,
      );

      final result = HybridTranslationResult(
        translatedText: translatedText,
        confidence: confidence,
        backend: ProcessingBackend.mlKit,
        processingTimeMs: processingTime.inMilliseconds,
        success: translatedText.isNotEmpty,
      );

      if (translatedText.isNotEmpty) {
        _saveToLocalHistory(
          sourceText: sourceText,
          targetText: translatedText,
          sourceLang: sourceLang,
          targetLang: targetLang,
          backend: tfliteText != null ? 'tflite' : 'ml_kit',
          category: complexity.intent.context.name,
        );
      }

      // #region agent log
      DebugSessionLog.log(
        'hybrid_translation_service.dart:translateText',
        'translate_done',
        data: {'backend': 'mlKit', 'success': translatedText.isNotEmpty},
        hypothesisId: 'H3',
      );
      // #endregion
      return result;
    } catch (e) {
      debugPrint('Translation error: $e');
      return HybridTranslationResult(
        translatedText: '',
        confidence: 0.0,
        backend: backend,
        processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        success: false,
        error: e.toString(),
      );
    }
  }

  /// Grammar check with hybrid routing
  Future<HybridGrammarResult> checkGrammar({
    required String text,
    required String language,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    final connectivityResult = await Connectivity().checkConnectivity();
    final isOffline = connectivityResult.contains(ConnectivityResult.none);
    final backend =
        isOffline ? ProcessingBackend.mlKit : ProcessingBackend.gemini;
    final startTime = DateTime.now();

    try {
      // Use Gemini (Strict Mode for Online)
      final onDeviceResult = await _onDeviceLLM.refineText(
        text,
        style: 'polite', // Default to polite for grammar corrections
      );

      final processingTime = DateTime.now().difference(startTime);

      return HybridGrammarResult(
        response: onDeviceResult,
        corrections: [], // Gemini returns text, not structured corrections
        backend: ProcessingBackend.gemini,
        processingTimeMs: processingTime.inMilliseconds,
        success: true,
      );
    } catch (e) {
      debugPrint('Grammar check error: $e');
      return HybridGrammarResult(
        response: '',
        corrections: [],
        backend: backend,
        processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        success: false,
        error: e.toString(),
      );
    }
  }

  /// Simplify text with hybrid routing
  Future<HybridSimplificationResult> simplifyText({
    required String text,
    required String targetComplexity,
    required String language,
    bool includeExplanation = false,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    final connectivityResult = await Connectivity().checkConnectivity();
    final isOffline = connectivityResult.contains(ConnectivityResult.none);

    final startTime = DateTime.now();
    try {
      // Strictly use Gemini for online, or provide info if offline
      if (isOffline && !kIsWeb) {
        return HybridSimplificationResult(
          simplifiedText:
              'Simplification requires an internet connection for advanced processing. Please connect and try again.',
          explanation: null,
          backend: ProcessingBackend.mlKit,
          processingTimeMs: 0,
          success: false,
          error: 'Offline',
        );
      }

      debugPrint(
          'HybridTranslationService: Executing Gemini Simplification (Strict Mode)');
      final onDeviceResult = await _onDeviceLLM.explainAndSimplify(
        text,
        simplicity: targetComplexity,
        targetLanguage: language,
      );
      final processingTime = DateTime.now().difference(startTime);

      return HybridSimplificationResult(
        simplifiedText: onDeviceResult,
        explanation: null,
        backend: ProcessingBackend.gemini,
        processingTimeMs: processingTime.inMilliseconds,
        success: true,
      );
    } catch (e) {
      debugPrint('Simplification error: $e');
      return HybridSimplificationResult(
        simplifiedText: '',
        explanation: null,
        backend: ProcessingBackend.gemini,
        processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        success: false,
        error: e.toString(),
      );
    }
  }

  /// Chat with assistant with hybrid routing
  Future<HybridChatResult> chat({
    required String message,
    List<Map<String, String>>? history,
    String? language,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    try {
      // Strictly use Gemini
      debugPrint('HybridTranslationService: Executing Gemini Chat (Strict Mode)');
      final result = await _onDeviceLLM.refineText(message);
      return HybridChatResult(
        response: result,
        backend: ProcessingBackend.gemini,
        success: true,
      );
    } catch (e) {
      debugPrint('Hybrid chat failed, falling back to Gemini');
      try {
        final result = await _onDeviceLLM.refineText(message);
        return HybridChatResult(
          response: result,
          backend: ProcessingBackend.gemini,
          success: true,
        );
      } catch (fallbackError) {
        debugPrint('Gemini fallback also failed: $fallbackError');
        return HybridChatResult(
          response:
              'Chat service is currently unavailable. Please try again later.',
          backend: ProcessingBackend.error,
          success: false,
          error: fallbackError.toString(),
        );
      }
    }
  }

  Future<String?> _tryTfliteTranslation({
    required String sourceText,
    required String sourceLang,
    required String targetLang,
  }) async {
    const supportedCodes = {'hi', 'mr', 'en'};
    if (!supportedCodes.contains(sourceLang) ||
        !supportedCodes.contains(targetLang) ||
        sourceLang == targetLang) {
      return null;
    }
    final pair = LanguagePair(
      source: Language.fromCode(sourceLang),
      target: Language.fromCode(targetLang),
    );
    if (!await _tfliteEngine.isLanguagePairAvailable(pair)) {
      return null;
    }
    final res = await _tfliteEngine.translate(
      text: sourceText,
      sourceLang: pair.source,
      targetLang: pair.target,
    );
    return res.success &&
            res.translatedText.isNotEmpty &&
            res.confidence >= _minTfliteConfidence &&
            _tfliteEngine.lastUnknownTokenRatio <= 0.5
        ? res.translatedText
        : null;
  }

  /// Explain text with hybrid routing
  Future<Map<String, dynamic>> explainText({
    required String text,
    required String targetLanguage,
    String? sourceLanguage,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    final routingContext = await _router.createContext(
      text: text,
      userPreference: userPreference,
      mode: 'explain',
    );
    final backend = await _router.routeAssistance(routingContext);

    try {
      if (backend != ProcessingBackend.gemini && !kIsWeb) {
        final offlineMap = await _offlineExplainService.explainAsMap(text);
        offlineMap['model'] = 'offline-rule-engine';
        offlineMap['backend'] = 'on_device';
        return offlineMap;
      }

      final jsonResponse = await _onDeviceLLM.explainTextWithContext(
        text,
        targetLanguage: targetLanguage,
        sourceLanguage: sourceLanguage,
      );

      jsonResponse['model'] = 'gemini-hybrid';
      jsonResponse['backend'] = 'gemini';
      if (!jsonResponse.containsKey('translation') ||
          jsonResponse['translation'] == null) {
        jsonResponse['translation'] = 'N/A';
      }
      if (!jsonResponse.containsKey('meaning') ||
          jsonResponse['meaning'] == null) {
        jsonResponse['meaning'] = jsonResponse.containsKey('explanation')
            ? jsonResponse['explanation']
            : 'Meaning unavailable.';
      }

      return jsonResponse;
    } catch (e) {
      debugPrint('Hybrid explain failed, trying offline rule engine: $e');
      try {
        final offlineMap = await _offlineExplainService.explainAsMap(text);
        offlineMap['model'] = 'offline-rule-engine-fallback';
        offlineMap['backend'] = 'on_device';
        return offlineMap;
      } catch (_) {
        return {
          'explanation': 'Explanation failed to generate.',
          'model': 'error',
          'backend': 'error',
        };
      }
    }
  }

  /// High-level orchestration for complex AI tasks (Claude + Gemini)
  Future<HybridOrchestrationResult> orchestrate({
    required String text,
    required String mode,
    required String language,
    String? complexity,
    String? situationalContext,
    DataUsagePreference? userPreference,
    String? userId,
  }) async {
    final connectivityResult = await Connectivity().checkConnectivity();
    final isOffline = connectivityResult.contains(ConnectivityResult.none);

    final startTime = DateTime.now();
    try {
      if (isOffline && !kIsWeb) {
        return HybridOrchestrationResult(
          response: 'Orchestration requires an internet connection.',
          claudeBase: 'N/A',
          backend: ProcessingBackend.mlKit,
          processingTimeMs: 0,
          success: false,
          error: 'Offline',
        );
      }

      // Strictly use Gemini
      debugPrint(
          'HybridTranslationService: Executing Gemini Orchestration (Strict Mode) - mode=$mode, language=$language');
      String resultText = '';

      if (mode == 'explain') {
        final explanation = await _onDeviceLLM.explainTextWithContext(text,
            targetLanguage: language);
        // Return the full JSON for the UI to parse everything (translation, meaning, instructions, etc.)
        resultText = jsonEncode(explanation);
      } else if (mode == 'assist') {
        final response = await _onDeviceLLM.getAssistantResponse(
            text, situationalContext ?? 'General', language);
        resultText = jsonEncode(response);
      } else if (mode == 'simplify') {
        resultText = await _onDeviceLLM.explainAndSimplify(text,
            simplicity: complexity ?? 'simple', targetLanguage: language);
      } else {
        resultText = await _onDeviceLLM.refineText(text);
      }

      debugPrint('Gemini orchestration result (${resultText.length} chars)');

      return HybridOrchestrationResult(
        response: resultText,
        claudeBase: 'N/A (Strict Gemini)',
        backend: ProcessingBackend.gemini,
        processingTimeMs: DateTime.now().difference(startTime).inMilliseconds,
        success: true,
      );
    } catch (e) {
      debugPrint('Hybrid orchestration failed: $e');
      return HybridOrchestrationResult(
        response: 'Service unavailable.',
        claudeBase: '',
        backend: ProcessingBackend.gemini,
        processingTimeMs: 0,
        success: false,
        error: e.toString(),
      );
    }
  }

  /// Dispose resources
  void dispose() {
    // No-op
  }

  /// Helper to save offline translations to local history for cloud synchronization
  void _saveToLocalHistory({
    required String sourceText,
    required String targetText,
    required String sourceLang,
    required String targetLang,
    required String backend,
    String? category,
  }) {
    _localStorageService.insertTranslation({
      'originalText': sourceText,
      'translatedText': targetText,
      'sourceLanguage': sourceLang,
      'targetLanguage': targetLang,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
      'isSynced': 0, // Mark for sync
      'category': category ?? 'General',
    }).catchError((e) {
      debugPrint('Error saving local history for sync: $e');
      return 0;
    });
  }
}

/// Result classes for hybrid operations

class HybridTranslationResult {
  final String translatedText;
  final double confidence;
  final ProcessingBackend backend;
  final int processingTimeMs;
  final bool success;
  final String? error;

  HybridTranslationResult({
    required this.translatedText,
    required this.confidence,
    required this.backend,
    required this.processingTimeMs,
    required this.success,
    this.error,
  });
}

class HybridGrammarResult {
  final String response;
  final List<Map<String, dynamic>> corrections;
  final ProcessingBackend backend;
  final int processingTimeMs;
  final bool success;
  final String? error;

  HybridGrammarResult({
    required this.response,
    required this.corrections,
    required this.backend,
    required this.processingTimeMs,
    required this.success,
    this.error,
  });
}

class HybridSimplificationResult {
  final String simplifiedText;
  final String? explanation;
  final ProcessingBackend backend;
  final int processingTimeMs;
  final bool success;
  final String? error;

  HybridSimplificationResult({
    required this.simplifiedText,
    this.explanation,
    required this.backend,
    required this.processingTimeMs,
    required this.success,
    this.error,
  });
}

/// Result of hybrid chat with backend indicator
class HybridChatResult {
  final String response;
  final ProcessingBackend backend;
  final bool success;
  final String? error;

  HybridChatResult({
    required this.response,
    required this.backend,
    required this.success,
    this.error,
  });
}

class HybridOrchestrationResult {
  final String response;
  final String claudeBase;
  final ProcessingBackend backend;
  final int processingTimeMs;
  final bool success;
  final String? error;

  HybridOrchestrationResult({
    required this.response,
    required this.claudeBase,
    required this.backend,
    required this.processingTimeMs,
    required this.success,
    this.error,
  });
}
