import 'package:flutter_test/flutter_test.dart';
import 'package:bhashalens_app/models/translation_history_entry.dart';
import 'package:bhashalens_app/services/smart_hybrid_router.dart';
import 'package:bhashalens_app/services/text_analysis_pipeline.dart';
import 'package:bhashalens_app/services/tflite_translation_engine.dart';

void main() {
  group('TextAnalysisPipeline', () {
    late TextAnalysisPipeline pipeline;

    setUp(() {
      pipeline = TextAnalysisPipeline();
    });

    test('detects Latin, Devanagari, and code-mixed scripts', () {
      final en = pipeline.analyzeScripts('Hello world');
      expect(en.dominantScript, TextScript.latin);
      expect(en.isCodeMixed, isFalse);

      final hi = pipeline.analyzeScripts('नमस्ते दुनिया');
      expect(hi.dominantScript, TextScript.devanagari);
      expect(hi.isCodeMixed, isFalse);

      final mixed = pipeline.analyzeScripts('Doctor ने prescription दिया');
      expect(mixed.isCodeMixed, isTrue);
    });

    test('scores simple text lower than high-sensitivity domain text', () {
      final simple = pipeline.assessComplexity(text: 'Good morning');
      final medicalUrgent = pipeline.assessComplexity(
        text: 'Emergency doctor needed immediately for patient in hospital ICU.',
        context: 'hospital',
      );

      expect(simple.score, lessThan(0.30));
      expect(medicalUrgent.score, greaterThanOrEqualTo(0.45));
      expect(medicalUrgent.score, greaterThan(simple.score));
    });

    test('calibrates confidence lower on wrong script or untranslated copy', () {
      final goodHi = pipeline.calibrateConfidence(
        sourceText: 'Hello friend',
        translatedText: 'नमस्ते दोस्त',
        sourceLang: 'en',
        targetLang: 'hi',
        backendPrior: 0.90,
      );

      final wrongScript = pipeline.calibrateConfidence(
        sourceText: 'Hello friend',
        translatedText: 'Hello friend',
        sourceLang: 'en',
        targetLang: 'hi',
        backendPrior: 0.90,
      );

      expect(goodHi, greaterThan(0.85));
      expect(wrongScript, lessThan(goodHi));
    });
  });

  group('SmartHybridRouter', () {
    late SmartHybridRouter router;

    setUp(() {
      router = SmartHybridRouter(batteryThreshold: 20);
    });

    test('estimates complexity using linguistic pipeline', () {
      expect(router.estimateComplexity(text: 'Hi'), ComplexityLevel.simple);
      expect(
        router.estimateComplexity(
          text:
              'Emergency! Please admit the patient immediately to the hospital ward and prepare the prescription.',
          context: 'hospital',
        ),
        ComplexityLevel.complex,
      );
    });

    test('routes offline, low-battery, and simple translations to mlKit', () async {
      final offlineCtx = const TranslationRoutingContext(
        networkStatus: NetworkStatus.offline,
        batteryLevel: 90,
        userPreference: DataUsagePreference.cellularAllowed,
        requestComplexity: ComplexityLevel.complex,
      );
      expect(await router.routeTranslation(offlineCtx), ProcessingBackend.mlKit);

      final lowBatteryCtx = const TranslationRoutingContext(
        networkStatus: NetworkStatus.wifi,
        batteryLevel: 10,
        userPreference: DataUsagePreference.cellularAllowed,
        requestComplexity: ComplexityLevel.complex,
      );
      expect(
        await router.routeTranslation(lowBatteryCtx),
        ProcessingBackend.mlKit,
      );

      final simpleCtx = const TranslationRoutingContext(
        networkStatus: NetworkStatus.wifi,
        batteryLevel: 80,
        userPreference: DataUsagePreference.cellularAllowed,
        requestComplexity: ComplexityLevel.simple,
      );
      expect(await router.routeTranslation(simpleCtx), ProcessingBackend.mlKit);
    });

    test('routes complex online translation and assistance to gemini', () async {
      final complexCtx = const TranslationRoutingContext(
        networkStatus: NetworkStatus.wifi,
        batteryLevel: 80,
        userPreference: DataUsagePreference.cellularAllowed,
        requestComplexity: ComplexityLevel.complex,
      );
      expect(
        await router.routeTranslation(complexCtx),
        ProcessingBackend.gemini,
      );

      final assistCtx = const AssistanceRoutingContext(
        networkStatus: NetworkStatus.wifi,
        batteryLevel: 80,
        userPreference: DataUsagePreference.cellularAllowed,
        requestComplexity: ComplexityLevel.simple,
      );
      expect(
        await router.routeAssistance(assistCtx),
        ProcessingBackend.gemini,
      );
    });
  });

  group('TFLiteTranslationEngine tokenization & decoding', () {
    test('tokenizes, decodes greedy logits, and detokenizes cleanly', () {
      final engine = TFLiteTranslationEngine();
      const pairKey = 'en-hi';
      engine.loadVocabularyFromString(
        pairKey,
        '<pad>\n<unk>\n<bos>\n<eos>\nhello\nworld\nनमस्ते\nदुनिया',
      );

      final ids = engine.tokenize('Hello world', pairKey, maxLen: 6);
      expect(ids, [2, 4, 5, 3, 0, 0]);

      // Simulate 3D logits for [2 (<bos>), 6 (नमस्ते), 7 (दुनिया), 3 (<eos>)]
      final logits = [
        [0.1, 0.1, 5.0, 0.1, 0.1, 0.1, 0.1, 0.1],
        [0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 9.0, 0.1],
        [0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 8.0],
        [0.1, 0.1, 0.1, 7.0, 0.1, 0.1, 0.1, 0.1],
      ];

      final decodedIds = engine.decodeLogitsGreedy(logits);
      expect(decodedIds, [2, 6, 7, 3]);
      expect(engine.detokenize(decodedIds, pairKey), 'नमस्ते दुनिया');
      expect(engine.lastUnknownTokenCount, 0);
      expect(engine.lastUnknownTokenRatio, 0.0);

      // Unknown tokens (both <unk> ID 1 and unmapped ID 99) are omitted and tracked
      expect(engine.detokenize([2, 1, 6, 99, 3], pairKey), 'नमस्ते');
      expect(engine.lastUnknownTokenCount, 2);
      expect(engine.lastUnknownTokenRatio, closeTo(2 / 3, 0.001));
    });
  });
}
