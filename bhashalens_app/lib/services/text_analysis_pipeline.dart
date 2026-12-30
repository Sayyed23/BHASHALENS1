import 'dart:math' as math;
import 'package:bhashalens_app/models/detected_intent.dart';
import 'package:bhashalens_app/services/rule_engine.dart';

/// Unicode script categories relevant to BhashaLens supported languages.
enum TextScript {
  latin,
  devanagari,
  bengali,
  gurmukhi,
  gujarati,
  tamil,
  telugu,
  kannada,
  malayalam,
  arabic,
  other,
}

/// Script distribution profile for an input or output string.
class ScriptProfile {
  final TextScript dominantScript;
  final Map<TextScript, int> counts;
  final int totalLetters;
  final bool isCodeMixed;

  const ScriptProfile({
    required this.dominantScript,
    required this.counts,
    required this.totalLetters,
    required this.isCodeMixed,
  });

  double ratioOf(TextScript script) {
    if (totalLetters == 0) return 0.0;
    return (counts[script] ?? 0) / totalLetters;
  }
}

/// Linguistic complexity assessment used for hybrid routing.
class ComplexityAssessment {
  final double score; // 0.0 to 1.0
  final int wordCount;
  final int sentenceCount;
  final double lexicalDiversity;
  final bool hasCodeMixing;
  final DetectedIntent intent;

  const ComplexityAssessment({
    required this.score,
    required this.wordCount,
    required this.sentenceCount,
    required this.lexicalDiversity,
    required this.hasCodeMixing,
    required this.intent,
  });
}

/// Custom NLP pipeline for script detection, linguistic complexity scoring,
/// and post-translation confidence calibration.
class TextAnalysisPipeline {
  final RuleEngine _ruleEngine;

  static const Map<String, TextScript> _languageScriptMap = {
    'en': TextScript.latin,
    'es': TextScript.latin,
    'fr': TextScript.latin,
    'de': TextScript.latin,
    'it': TextScript.latin,
    'pt': TextScript.latin,
    'hi': TextScript.devanagari,
    'mr': TextScript.devanagari,
    'bn': TextScript.bengali,
    'pa': TextScript.gurmukhi,
    'gu': TextScript.gujarati,
    'ta': TextScript.tamil,
    'te': TextScript.telugu,
    'kn': TextScript.kannada,
    'ml': TextScript.malayalam,
    'ur': TextScript.arabic,
    'ar': TextScript.arabic,
  };

  TextAnalysisPipeline({RuleEngine? ruleEngine})
      : _ruleEngine = ruleEngine ?? RuleEngine();

  /// Analyze Unicode script distribution and code-mixing.
  ScriptProfile analyzeScripts(String text) {
    final counts = <TextScript, int>{};
    var totalLetters = 0;

    for (final rune in text.runes) {
      final script = _classifyRune(rune);
      if (script == null) continue;
      counts[script] = (counts[script] ?? 0) + 1;
      totalLetters++;
    }

    if (totalLetters == 0) {
      return const ScriptProfile(
        dominantScript: TextScript.other,
        counts: {},
        totalLetters: 0,
        isCodeMixed: false,
      );
    }

    var dominant = TextScript.other;
    var maxCount = -1;
    var significantScripts = 0;

    counts.forEach((script, count) {
      if (count > maxCount) {
        maxCount = count;
        dominant = script;
      }
      if (count / totalLetters >= 0.15) {
        significantScripts++;
      }
    });

    return ScriptProfile(
      dominantScript: dominant,
      counts: Map.unmodifiable(counts),
      totalLetters: totalLetters,
      isCodeMixed: significantScripts > 1,
    );
  }

  /// Score linguistic complexity using tokenization, TTR, sentence density,
  /// code-mixing, and RuleEngine domain/sensitivity signals.
  ComplexityAssessment assessComplexity({
    required String text,
    String? context,
    List<dynamic>? history,
  }) {
    final trimmed = text.trim();
    final intent = _ruleEngine.analyze(trimmed);
    final scriptProfile = analyzeScripts(trimmed);

    if (trimmed.isEmpty) {
      return ComplexityAssessment(
        score: 0.0,
        wordCount: 0,
        sentenceCount: 0,
        lexicalDiversity: 0.0,
        hasCodeMixing: false,
        intent: intent,
      );
    }

    final tokens = tokenizeWords(trimmed);
    final wordCount = tokens.length;
    final uniqueTokens = tokens.toSet().length;
    final lexicalDiversity = wordCount > 0 ? uniqueTokens / wordCount : 0.0;

    final sentences = trimmed
        .split(RegExp(r'[.!?।\n]+'))
        .where((s) => s.trim().isNotEmpty)
        .length;
    final sentenceCount = math.max(1, sentences);

    final lengthScore = math.min(1.0, wordCount / 40.0);
    final clauseScore = math.min(1.0, (sentenceCount - 1) / 4.0);
    final diversityScore = wordCount >= 6 ? lexicalDiversity : 0.2;

    var domainBoost = 0.0;
    if (intent.sensitivity == SensitivityLevel.high) {
      domainBoost += 0.25;
    } else if (intent.sensitivity == SensitivityLevel.medium) {
      domainBoost += 0.12;
    }
    if (intent.context != ContextType.general) {
      domainBoost += 0.1;
    }
    if (scriptProfile.isCodeMixed) {
      domainBoost += 0.15;
    }
    if (context != null && context.trim().isNotEmpty) {
      domainBoost += 0.15;
    }
    if (history != null && history.isNotEmpty) {
      domainBoost += 0.1;
    }

    final rawScore = (0.40 * lengthScore) +
        (0.20 * clauseScore) +
        (0.15 * diversityScore) +
        domainBoost;

    return ComplexityAssessment(
      score: rawScore.clamp(0.0, 1.0),
      wordCount: wordCount,
      sentenceCount: sentenceCount,
      lexicalDiversity: lexicalDiversity,
      hasCodeMixing: scriptProfile.isCodeMixed,
      intent: intent,
    );
  }

  /// Calibrate translation confidence using length ratio, target script
  /// consistency, and untranslated-token overlap.
  double calibrateConfidence({
    required String sourceText,
    required String translatedText,
    required String sourceLang,
    required String targetLang,
    required double backendPrior,
  }) {
    final src = sourceText.trim();
    final tgt = translatedText.trim();
    if (src.isEmpty || tgt.isEmpty) return 0.0;

    var score = backendPrior.clamp(0.0, 1.0);

    // 1. Length-ratio sanity check (characters)
    final ratio = tgt.length / math.max(1, src.length);
    if (ratio < 0.25 || ratio > 4.0) {
      score -= 0.25;
    } else if (ratio < 0.4 || ratio > 2.8) {
      score -= 0.10;
    }

    // 2. Target script consistency check
    final expectedScript = _languageScriptMap[targetLang.toLowerCase()];
    if (expectedScript != null) {
      final tgtProfile = analyzeScripts(tgt);
      if (tgtProfile.totalLetters > 0) {
        final targetScriptRatio = tgtProfile.ratioOf(expectedScript);
        if (targetScriptRatio < 0.30) {
          score -= 0.25;
        } else if (targetScriptRatio >= 0.75) {
          score += 0.03;
        }
      }
    }

    // 3. Untranslated copy check when source and target languages differ
    if (sourceLang.toLowerCase() != targetLang.toLowerCase() &&
        sourceLang.toLowerCase() != 'auto') {
      final srcTokens = tokenizeWords(src)
          .where((t) => !RegExp(r'^\d+$').hasMatch(t))
          .toSet();
      final tgtTokens = tokenizeWords(tgt)
          .where((t) => !RegExp(r'^\d+$').hasMatch(t))
          .toSet();
      if (srcTokens.isNotEmpty && tgtTokens.isNotEmpty) {
        final overlap = srcTokens.intersection(tgtTokens).length;
        final overlapRatio = overlap / srcTokens.length;
        if (overlapRatio > 0.75 && srcTokens.length >= 2) {
          score -= 0.20;
        }
      }
    }

    return score.clamp(0.05, 0.99);
  }

  /// Normalize and tokenize text into lowercase words across Unicode scripts.
  List<String> tokenizeWords(String text) {
    return text
        .toLowerCase()
        .split(RegExp(r'[\s,.!?;:"()\[\]{}/\\|<>@#$%^&*_+=~`।]+'))
        .where((token) => token.isNotEmpty)
        .toList();
  }

  TextScript? _classifyRune(int rune) {
    if ((rune >= 0x0041 && rune <= 0x005A) ||
        (rune >= 0x0061 && rune <= 0x007A)) {
      return TextScript.latin;
    }
    if (rune >= 0x0900 && rune <= 0x097F) return TextScript.devanagari;
    if (rune >= 0x0980 && rune <= 0x09FF) return TextScript.bengali;
    if (rune >= 0x0A00 && rune <= 0x0A7F) return TextScript.gurmukhi;
    if (rune >= 0x0A80 && rune <= 0x0AFF) return TextScript.gujarati;
    if (rune >= 0x0B80 && rune <= 0x0BFF) return TextScript.tamil;
    if (rune >= 0x0C00 && rune <= 0x0C7F) return TextScript.telugu;
    if (rune >= 0x0C80 && rune <= 0x0CFF) return TextScript.kannada;
    if (rune >= 0x0D00 && rune <= 0x0D7F) return TextScript.malayalam;
    if (rune >= 0x0600 && rune <= 0x06FF) return TextScript.arabic;
    return null;
  }
}
