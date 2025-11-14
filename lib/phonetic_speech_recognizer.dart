import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'homophones.dart';

enum PhoneticType {
  alphabet,
  koreanAlphabet,
  number,
  englishWordsOrSentence,
  japaneseAlphabet,
  koreanNumber,
  allLanguageSupport,
  paragraphsMapping
}

/// Download progress data class
class DownloadProgress {
  final int progress;
  final String status;
  final int downloadedBytes;
  final int totalBytes;
  final int downloadedMB;
  final int totalMB;

  DownloadProgress({
    required this.progress,
    required this.status,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.downloadedMB,
    required this.totalMB,
  });

  factory DownloadProgress.fromMap(Map<String, dynamic> map) {
    return DownloadProgress(
      progress: map['progress'] ?? 0,
      status: map['status'] ?? '',
      downloadedBytes: map['downloadedBytes'] ?? 0,
      totalBytes: map['totalBytes'] ?? 0,
      downloadedMB: map['downloadedMB'] ?? 0,
      totalMB: map['totalMB'] ?? 0,
    );
  }

  double get progressPercent => progress / 100.0;

  String get formattedProgress {
    if (totalMB > 0) {
      return '$downloadedMB MB / $totalMB MB';
    } else {
      return '$downloadedMB MB downloaded';
    }
  }

  @override
  String toString() {
    return 'DownloadProgress(progress: $progress%, status: $status, size: $formattedProgress)';
  }
}

class PhoneticSpeechRecognizer {
  final Map<String, List<String>> homophones = Homophones.homophones;
  static Timer? _sentenceTimeoutTimer;
  static String? _lastPartial;
  // Function words that should always be highlighted as correct
  static const Set<String> functionWords = {
    'a',
  };

  List<int> errorWordsIndexes = [];
  List<int> errorPronouncationList = [];
  List<int> correctPronouncationList = [];

  static const MethodChannel _channel =
      MethodChannel('phonetic_speech_recognizer');

  static const EventChannel _downloadProgressChannel =
      EventChannel('download_model_progress');
  static Stream<DownloadProgress>? _downloadProgressStream;

  static StreamSubscription<DownloadProgress>? _progressSubscription;

  /// Get download progress stream
  static Stream<DownloadProgress> get downloadProgressStream {
    _downloadProgressStream ??= _downloadProgressChannel
        .receiveBroadcastStream("download_progress")
        .map((data) =>
            DownloadProgress.fromMap(Map<String, dynamic>.from(data)));
    return _downloadProgressStream!;
  }

  /// Download model with progress tracking
  static Future<bool> downloadModelWithProgress() async {
    try {
      // Start listening to progress and log only percentage
      _progressSubscription?.cancel();
      _progressSubscription = downloadProgressStream.listen(
        (progress) {
          print('${progress.progress}%');
        },
      );

      final result = await _channel.invokeMethod('downloadModel');
      return result ?? false;
    } catch (e) {
      print('Error downloading model: $e');
      return false;
    }
  }

  static Future<bool> isModelReady() async {
    try {
      final result = await _channel.invokeMethod('isModelReady');
      return result ?? false;
    } catch (e) {
      print('Error checking model status: $e');
      return false;
    }
  }

  ScrollController controller = ScrollController();

  static Future<String?> getPlatformVersion() async {
    try {
      final String? version = await _channel.invokeMethod('getPlatformVersion');
      return version;
    } on PlatformException catch (e) {
      if (kDebugMode) {
        log("Error: ${e.message}");
      }
      return null;
    }
  }

  static Future<bool> stopRecognition({void Function()? callback}) async {
    await Future.delayed(Duration(milliseconds: 50));
    _sentenceTimeoutTimer?.cancel();
    try {
      final bool result = await _channel.invokeMethod('stopRecognition');
      if (callback != null) {
        callback.call();
      }
      return result;
    } catch (e) {
      throw PlatformException(code: 'STOP_ERROR', message: e.toString());
    }
  }

  static Future<bool> isListening() async {
    try {
      final bool result = await _channel.invokeMethod('isListening');
      return result;
    } catch (e) {
      throw PlatformException(code: 'STOP_ERROR', message: e.toString());
    }
  }

  Stream<String> listenToStream() {
    return getDataStream().map((dynamic data) {
      if (data != null && data is Map) {
        return data.keys.first.toString();
      }
      return "";
    });
  }

// The supporting function that gets the raw data stream
  Stream<dynamic> getDataStream() {
    final EventChannel eventChannel =
        EventChannel('phonetic_speech_recognizer/partial_results');
    return eventChannel.receiveBroadcastStream();
  }

  /// Builds a lookup table that maps each word in the input text to its corresponding sentence index.
  /// Empty lookup table List<int> sentenceCounts = List.filled(words.length, 0);
  ///
  /// sentence count increases if atleast half of the words in sentence has been spoken
  ///
  /// Sentence: Hello world. This is sentence two! How are you?
  /// Words: ["Hello", "world", "This", "is", "sentence", "two", "How", "are", "you"]
  /// Lookup table: [1, 1, 2, 2, 2, 2, 3, 3, 3]
  ///
  /// This is done by splitting the text into sentences, then splitting each sentence into words, and then
  /// mapping each word to its corresponding sentence index.
  ///
  /// The reason for this is to allow us to know which sentence a word belongs to when we receive the
  /// partial recognition results from the native code.
  List<int> _buildSentenceCountLookup(String text) {
    List<String> words = text.split(RegExp(r'\s+'));
    List<int> sentenceCounts = List.filled(words.length, 0);

    int currentSentenceCount = 0;
    int wordIndex = 0;

    List<String> sentences = text.split(RegExp(r'[.!?]+\s*'));

    for (int sentenceIndex = 0;
        sentenceIndex < sentences.length;
        sentenceIndex++) {
      String sentence = sentences[sentenceIndex].trim();
      if (sentence.isEmpty) continue;

      List<String> sentenceWords = sentence.split(RegExp(r'\s+'));
      currentSentenceCount = sentenceIndex;

      // Calculate the halfway point of the sentence
      int halfwayPoint = (sentenceWords.length / 2).ceil();
      bool hasReachedHalfway = false;

      for (int i = 0;
          i < sentenceWords.length && wordIndex < words.length;
          i++) {
        // If we've reached the halfway point for the first time, increment the sentence count
        if (i >= halfwayPoint && !hasReachedHalfway) {
          currentSentenceCount++;
          hasReachedHalfway = true;
        }

        sentenceCounts[wordIndex] = currentSentenceCount;
        wordIndex++;
      }
    }

    return sentenceCounts;
  }

  /// Helper method to calculate the position of a word in the rendered text
  double _calculateWordPosition({
    required int wordIndex,
    required List<String> words,
    required double fontSize,
    required double lineSpace,
    required double containerWidth,
  }) {
    if (wordIndex >= words.length) return 0.0;

    // Estimate character width (approximately 0.6 * fontSize for most fonts)
    double charWidth = fontSize * 0.6;
    double spaceWidth = fontSize * 0.3;
    double lineHeight = fontSize * lineSpace;

    double currentX = 0.0;
    double currentY = 0.0;
    int currentLine = 0;

    for (int i = 0; i <= wordIndex; i++) {
      String word = words[i];
      double wordWidth = word.length * charWidth;

      // Check if word fits on current line
      if (currentX + wordWidth > containerWidth && currentX > 0) {
        // Move to next line
        currentLine++;
        currentY = currentLine * lineHeight;
        currentX = 0.0;
      }

      if (i == wordIndex) {
        break;
      }

      currentX += wordWidth + spaceWidth;
    }

    return currentY;
  }

  void _scrollToCurrentPosition({
    required ScrollController controller,
    required int currentWordIndex,
    required List<String> words,
    required double fontSize,
    required double lineSpace,
    required double scrollSpeedPerSecond, // pixels per second
  }) {
    if (!controller.hasClients || currentWordIndex < 0) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!controller.hasClients) return;

      int currentSentence = _getSentenceFromWordIndex(currentWordIndex, words);

      double estimatedPosition = _estimateSentencePosition(
        sentenceIndex: currentSentence,
        fontSize: fontSize,
        lineSpace: lineSpace,
      );

      double maxScroll = controller.position.maxScrollExtent;
      estimatedPosition = estimatedPosition.clamp(0.0, maxScroll);
      if (estimatedPosition <= 100) {
        estimatedPosition = 100;
      }

      // Cancel any running scroll animation for smoother control
      controller.jumpTo(controller.offset);

      // Calculate distance
      double distance = estimatedPosition - controller.offset;

      // Determine time from speed
      int durationMs = (distance.abs() / scrollSpeedPerSecond * 1000).round();

      if (durationMs > 0) {
        controller.animateTo(
          estimatedPosition,
          duration: Duration(milliseconds: durationMs),
          curve: Curves.linear, // constant speed
        );
      }
    });
  }

// Helper method to determine which sentence a word index belongs to
  int _getSentenceFromWordIndex(int wordIndex, List<String> words) {
    if (wordIndex < 0 || wordIndex >= words.length) return 0;

    int sentenceCount = 0;
    int currentWordCount = 0;

    String fullText = words.join(' ');
    List<String> sentences = fullText.split(RegExp(r'[.!?]+\s*'));

    for (String sentence in sentences) {
      List<String> sentenceWords = sentence.trim().split(RegExp(r'\s+'));
      if (sentence.trim().isEmpty) continue;

      if (wordIndex < currentWordCount + sentenceWords.length) {
        return sentenceCount;
      }

      currentWordCount += sentenceWords.length;
      sentenceCount++;
    }

    return sentenceCount;
  }

// Helper method to get the actual sentence text
  String _getSentenceText(int sentenceIndex, List<String> words) {
    if (sentenceIndex < 0) return "";

    String fullText = words.join(' ');
    List<String> sentences = fullText.split(RegExp(r'[.!?]+\s*'));

    if (sentenceIndex < sentences.length) {
      return sentences[sentenceIndex].trim();
    }

    return "";
  }

// Estimate position based on sentence index
  double _estimateSentencePosition({
    required int sentenceIndex,
    required double fontSize,
    required double lineSpace,
  }) {
    if (sentenceIndex < 0) return 0.0;

    // Assume average 3-4 lines per sentence (more realistic for reading passages)
    double linesPerSentence = 3;
    double lineHeight = fontSize * lineSpace;

    return sentenceIndex * linesPerSentence * lineHeight;
  }

  Widget displayMistakeWords({
    required List<int> errorWordsList,
    required List<int> errorPronunciationList,
    required List<int> correctPronouncationList,
    required String randomText,
    required int totalWords,
    required Color defaultTextColor,
    required Color highlightWrongColor,
    required double fontSize,
    required double lineSpace,
  }) {
    int correctWords = correctPronouncationList.length;
    int mispronounced = errorPronunciationList.length;
    int skippedWords = errorWordsList.length;

    int totalSpokenWords = correctWords + mispronounced;
    int totalProcessedWords = correctWords + mispronounced + skippedWords;

    // Scores
    int pronunciationScore = correctWords; // out of totalSpokenWords
    int fluencyScore = correctWords; // out of totalWords

    // Accuracy: correct words out of total words
    double accuracyPercentageDouble = (correctWords / totalWords) * 100;
    int accuracyPercentage = accuracyPercentageDouble.toInt();
    AccuracyStore().accuracyPercentage = accuracyPercentage;

    // Split the text into words
    final List<String> words = randomText.split(' ');

    // Function to truncate error words
    String processWord(String word, bool isError) {
      // if (isError && word.length > 3) {
      //   int midPoint = word.length ~/ 2;
      //   return '${word.substring(0, midPoint)}•••${word.substring(word.length - midPoint)}';
      // }
      return word;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Top section with progress indicators
        Padding(
          padding: const EdgeInsets.only(bottom: 16.0),
          child: Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.grey.withOpacity(0.2),
                  spreadRadius: 1,
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                // Circular progress indicator
                SizedBox(
                  width: 80, //progress bar circular height
                  height: 80,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 120,
                        height: 120,
                        child: CircularProgressIndicator(
                          value: accuracyPercentage / 100, // 60%
                          strokeWidth: 5,
                          backgroundColor: Colors.grey.shade200,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Colors.blue,
                          ),
                        ),
                      ),
                      Text(
                        "$accuracyPercentage%",
                        style: TextStyle(
                          fontSize: 18, // Increased font size
                          fontWeight: FontWeight.bold,
                          color: Colors.blue,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 24),
                // Metrics
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildMetricRow("Pronunciation", pronunciationScore,
                          totalWords, Colors.green),
                      const SizedBox(height: 8),
                      // _buildMetricRow("Fluency", fluencyScore,  totalSpokenWords, Colors.blue),
                      // const SizedBox(height: 8),
                      _buildMetricRow(
                          "Mistakes",
                          (totalWords - pronunciationScore),
                          totalWords,
                          Colors.red),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // Text content
        Flexible(
          child: Container(
            padding: const EdgeInsets.all(16.0),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.grey.withOpacity(0.2),
                  spreadRadius: 1,
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: SingleChildScrollView(
              child: RichText(
                textAlign: TextAlign.left,
                text: TextSpan(
                  style: TextStyle(
                    fontSize: fontSize,
                    color: defaultTextColor,
                    height: lineSpace,
                  ),
                  children: List.generate(words.length, (index) {
                    bool isError = errorWordsList.contains(index);
                    return TextSpan(
                      text: processWord(words[index], isError) +
                          (index < words.length - 1 ? ' ' : ''),
                      style: TextStyle(
                        color: isError ? highlightWrongColor : defaultTextColor,
                        fontWeight:
                            isError ? FontWeight.bold : FontWeight.normal,
                        decoration: isError
                            ? TextDecoration.lineThrough
                            : TextDecoration.none,
                      ),
                    );
                  }),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

// Helper widget for the metrics
  Widget _buildMetricRow(String label, int value, int totalWords, Color color) {
    return Row(
      children: [
        Text(
          "$label: ",
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Colors.black,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          "$value/$totalWords",
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  void startAutoScroll(ScrollController controller, int autoScrollSpeed) {
    if (!controller.hasClients) return;

    if (autoScrollSpeed == 0) {
      final double currentOffset = controller.offset;
      controller.jumpTo(currentOffset);
      return;
    }
    final double maxScroll = controller.position.maxScrollExtent;
    final double currentOffset = controller.offset;

    // Check if already at the end
    if (currentOffset >= maxScroll) return;

    // Calculate remaining distance and animation duration
    final double distance = maxScroll - currentOffset;
    final int durationMs = (distance * autoScrollSpeed / 10).ceil();
    final Duration duration = Duration(milliseconds: durationMs);

    // Start smooth scroll animation
    controller.animateTo(
      maxScroll,
      duration: duration,
      curve: Curves.linear,
    );
  }

  static Future<dynamic> recognize({
    required PhoneticType type,
    String? languageCode,
    required int timeout,
    String? sentence,
    bool sendKeyOnly = true,
  }) async {
    var homoPhones = Homophones();
    if (timeout < 0) {
      throw ArgumentError('Timeout must be a positive value');
    }

    try {
      final dynamic raw = await _channel.invokeMethod('recognize', {
        'type': type.toString().split('.').last,
        'languageCode': languageCode,
        'timeout': timeout,
        'sentence': sentence,
        'sendKeyOnly': sendKeyOnly,
      });

      if (raw == null) {
        debugPrint("RESULT LIBS: null response from native side");
        return "";
      }

      debugPrint("RESULT LIBS: Raw native response: $raw");
      return raw;
    } on PlatformException catch (e) {
      debugPrint("RESULT LIBS: Platform Exception - ${e.code}: ${e.message}");
      if (kDebugMode) {
        log("Speech Recognition Error: ${e.code} - ${e.message}");
      }
      return "";
    } catch (e) {
      debugPrint("RESULT LIBS: Unexpected error: $e");
      return "";
    }
  }

  /// Checks if the recognized sentence contains mandatory words.
  ///
  /// If [andCase] is true, all words in [mandatoryWordsList] must be present
  /// in the [recognizedSentence] in order. If [andCase] is false, at least one
  /// word from [mandatoryWordsList] must be present in the [recognizedSentence].
  ///
  /// If [andCase] is false, atleast one word in [mandatoryWordsList] must be present
  bool mandatoryWords(
      {required List<String> mandatoryWordsList,
      required String recognizedSentence,
      bool andCase = true}) {
    final lowerCaseSentence = recognizedSentence.toLowerCase();
    final lowerCaseMandatoryWords =
        mandatoryWordsList.map((word) => word.toLowerCase()).toList();

    if (andCase) {
      // AND case: All words must be present in order
      int lastIndex = -1;

      for (String word in lowerCaseMandatoryWords) {
        int currentIndex = lowerCaseSentence.indexOf(word);

        if (currentIndex == -1 || currentIndex < lastIndex) {
          return false; // word not found or order is incorrect
        }

        lastIndex = currentIndex;
      }

      return true;
    } else {
      // OR case: At least one word from mandatory list must be present
      for (String word in lowerCaseMandatoryWords) {
        if (lowerCaseSentence.contains(word)) {
          return true; // Found at least one mandatory word
        }
      }

      return false; // No mandatory words found
    }
  }

  static bool _arePhoneticallySimilar(String a, String b) {
    final Map<String, String> similarMap = {
      'j': 'g',
      'g': 'j',
      't': 'd',
      'd': 't',
      'm': 'n',
      'n': 'm',
      'b': 'p',
      'p': 'b',
    };

    // Normalize to lowercase
    a = a.trim().toLowerCase();
    b = b.trim().toLowerCase();

    if (a == b) return true;
    if (a.length == 1 && b.length == 1 && similarMap[a] == b) return true;

    return false;
  }
}

class AccuracyStore {
  static final AccuracyStore _instance = AccuracyStore._internal();
  factory AccuracyStore() => _instance;
  AccuracyStore._internal();

  int accuracyPercentage = 0;
}

class DisplayMistakeWords extends StatefulWidget {
  final List<int> errorWordsList;
  final List<int> errorPronunciationList;
  final List<int> correctPronouncationList;
  final String randomText;
  final String timeTaken;
  final String paragraphTitle;
  final int totalWords;
  final Color defaultTextColor;
  final Color highlightWrongColor;
  final double fontSize;
  final double lineSpace;
  final String feedbackTitle;
  final Color feedBackColor;
  final Function(bool) onContentExpanded;
  final bool hasContentExpandedFromState;

  const DisplayMistakeWords(
      {super.key,
      required this.errorWordsList,
      required this.errorPronunciationList,
      required this.correctPronouncationList,
      required this.randomText,
      required this.totalWords,
      required this.defaultTextColor,
      required this.highlightWrongColor,
      required this.fontSize,
      required this.lineSpace,
      required this.feedbackTitle,
      required this.feedBackColor,
      required this.onContentExpanded,
      required this.hasContentExpandedFromState,
      this.timeTaken = "",
      required this.paragraphTitle});

  @override
  State<DisplayMistakeWords> createState() => _DisplayMistakeWordsState();
}

class _DisplayMistakeWordsState extends State<DisplayMistakeWords> {
  final ValueNotifier _isExpanded = ValueNotifier<bool>(false);

  @override
  Widget build(BuildContext context) {
    int correctWords = widget.correctPronouncationList.length;
    int mispronounced = widget.errorPronunciationList.length;
    int skippedWords = widget.errorWordsList.length;

    int totalSpokenWords = correctWords + mispronounced;
    int totalProcessedWords = correctWords + mispronounced + skippedWords;

    // Scores
    int pronunciationScore = correctWords;
    int fluencyScore = correctWords;

    double accuracyPercentageDouble = (correctWords / widget.totalWords) * 100;
    int accuracyPercentage = accuracyPercentageDouble.toInt();
    AccuracyStore().accuracyPercentage = accuracyPercentage;

    final List<String> words = widget.randomText.split(' ');

    String processWord(String word, bool isError) {
      return word;
    }

    Widget buildMetricRow(
        String label, int value, int totalWords, Color color) {
      return Row(
        children: [
          Text(
            "$label: ",
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w300,
              color: Colors.black,
            ),
          ),
          const SizedBox(width: 8),
          Row(
            children: [
              Text(
                "$value",
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: color,
                ),
              ),
              Text(
                "/$totalWords",
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Colors.black,
                ),
              ),
            ],
          ),
        ],
      );
    }

    Widget buildMetricRow2(String label, String value, Color color) {
      return Row(
        children: [
          Text(
            "$label: ",
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w300,
              color: Colors.black,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ],
      );
    }

    List<TextSpan> wordSpans = List.generate(words.length, (index) {
      bool isError = widget.errorWordsList.contains(index);
      return TextSpan(
        text: processWord(words[index], isError) +
            (index < words.length - 1 ? ' ' : ''),
        style: TextStyle(
          wordSpacing: 3,
          color: isError ? widget.highlightWrongColor : widget.defaultTextColor,
          fontWeight: FontWeight.w400,
          // isError ? FontWeight.bold : FontWeight.normal,
          decoration:
              isError ? TextDecoration.lineThrough : TextDecoration.none,
        ),
      );
    });

    TextStyle defaultStyle = TextStyle(
      fontSize: widget.fontSize,
      color: widget.defaultTextColor,
      height: widget.lineSpace,
    );

    TextSpan lessSpan = TextSpan(
      text: ' View less',
      style: TextStyle(
        fontSize: 16,
        color: Colors.blue,
      ),
      recognizer: TapGestureRecognizer()
        ..onTap = () {
          // _isExpanded.value = false;
        },
    );

    TextSpan fullSpan = TextSpan(
      style: defaultStyle,
      children: [
        ...wordSpans,
        lessSpan,
      ],
    );

    return ValueListenableBuilder(
        valueListenable: _isExpanded,
        builder: (context, expanded, child) {
          return widget.hasContentExpandedFromState
              ? AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeInOut,
                  padding: const EdgeInsets.all(16.0),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(30),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.grey.withOpacity(0.2),
                        spreadRadius: 1,
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            widget.paragraphTitle,
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.w600),
                          ),
                          SizedBox(
                            height: 8,
                          ),
                          IconButton(
                              onPressed: () {
                                _isExpanded.value = false;
                                widget.onContentExpanded(_isExpanded.value);
                              },
                              icon: Icon(
                                Icons.clear,
                              )),
                        ],
                      ),
                      RichText(
                        text: TextSpan(
                          style: defaultStyle,
                          children: [
                            ...wordSpans,
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Visibility(
                      visible: !widget.hasContentExpandedFromState,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 16.0),
                        child: Container(
                          padding: const EdgeInsets.all(16.0),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(30),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.grey.withOpacity(0.2),
                                spreadRadius: 1,
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Column(
                            children: [
                              Text(
                                widget.feedbackTitle,
                                style: TextStyle(
                                  fontSize: 25,
                                  fontWeight: FontWeight.w600,
                                  color: widget.feedBackColor,
                                ),
                                // color: de,
                                // textOptions:
                                //     TextOptions(fontSize: 25.sp, fontWeight: FontWeight.w600),
                                // textType: TextTypeConstants.custom,
                              ),
                              SizedBox(
                                height: 20,
                              ),
                              Row(
                                children: [
                                  SizedBox(
                                    width: 80,
                                    height: 80,
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        SizedBox(
                                          width: 120,
                                          height: 120,
                                          child: CircularProgressIndicator(
                                            value: accuracyPercentage / 100,
                                            strokeWidth: 3,
                                            backgroundColor:
                                                Colors.grey.shade200,
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                              accuracyPercentage < 50
                                                  ? Colors.red
                                                  : Colors.green,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          "$accuracyPercentage%",
                                          style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                            color: accuracyPercentage < 50
                                                ? Colors.red
                                                : Colors.green,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 24),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        buildMetricRow2("Time spent",
                                            widget.timeTaken, Colors.black),
                                        buildMetricRow(
                                            "Pronunciation",
                                            pronunciationScore,
                                            widget.totalWords,
                                            Colors.green),
                                        const SizedBox(height: 8),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      height: expanded ? 330 : null,
                      padding: const EdgeInsets.all(16.0),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(30),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withOpacity(0.2),
                            spreadRadius: 1,
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: expanded
                          ? SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.paragraphTitle,
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w600),
                                  ),
                                  SizedBox(
                                    height: 8,
                                  ),
                                  RichText(
                                    textAlign: TextAlign.left,
                                    text: fullSpan,
                                  ),
                                ],
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.paragraphTitle,
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600),
                                ),
                                SizedBox(
                                  height: 8,
                                ),
                                LayoutBuilder(
                                  builder: (context, constraints) {
                                    TextPainter fullPainter = TextPainter(
                                      text: TextSpan(
                                          style: defaultStyle,
                                          children: wordSpans),
                                      textDirection: TextDirection.ltr,
                                      maxLines: 5,
                                    );
                                    fullPainter.layout(
                                        maxWidth: constraints.maxWidth);

                                    if (!fullPainter.didExceedMaxLines) {
                                      return RichText(
                                        textAlign: TextAlign.left,
                                        text: TextSpan(
                                            style: defaultStyle,
                                            children: wordSpans),
                                      );
                                    }

                                    TextSpan moreSpan = TextSpan(
                                      text: ' View more',
                                      style: TextStyle(
                                        fontSize: 15,
                                        color: Colors.blue,
                                      ),
                                      recognizer: TapGestureRecognizer()
                                        ..onTap = () {
                                          _isExpanded.value = true;
                                          widget.onContentExpanded(
                                              _isExpanded.value);
                                        },
                                    );

                                    int left = 0;
                                    int right = words.length - 1;
                                    int best = 0;

                                    while (left <= right) {
                                      int mid = left + (right - left) ~/ 2;
                                      List<TextSpan> prefix =
                                          wordSpans.sublist(0, mid + 1);
                                      TextSpan testSpan = TextSpan(
                                        style: defaultStyle,
                                        children: [
                                          ...prefix,
                                          TextSpan(
                                              text: '... ',
                                              style: defaultStyle),
                                          moreSpan,
                                        ],
                                      );
                                      TextPainter tp = TextPainter(
                                        text: testSpan,
                                        textDirection: TextDirection.ltr,
                                        maxLines: 10,
                                      );
                                      tp.layout(maxWidth: constraints.maxWidth);

                                      if (!tp.didExceedMaxLines) {
                                        best = mid;
                                        left = mid + 1;
                                      } else {
                                        right = mid - 1;
                                      }
                                    }

                                    List<TextSpan> prefix =
                                        wordSpans.sublist(0, best + 1);
                                    TextSpan truncatedSpan = TextSpan(
                                      style: defaultStyle,
                                      children: [
                                        ...prefix,
                                        TextSpan(
                                            text: '... ', style: defaultStyle),
                                        moreSpan,
                                      ],
                                    );

                                    return InkWell(
                                      onTap: () {
                                        _isExpanded.value = true;
                                        widget.onContentExpanded(
                                            _isExpanded.value);
                                      },
                                      child: RichText(
                                        textAlign: TextAlign.left,
                                        text: truncatedSpan,
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                    ),
                  ],
                );
        });
  }
}

class RealTimeSentenceHighlighter extends StatelessWidget {
  final String actualText;
  final List<String> userSentences; // cumulative user inputs
  final Color highlightCorrectColor;
  final Color highlightWrongColor;
  final Color defaultTextColor;
  final double fontSize;
  final double lineSpacing;
  final void Function({
    int? correctWords,
    int? wrongWords,
    int? currentSentenceIndex,
    bool? isSentenceCompleted,
    int? totalSentences,
    double? sentenceCompletionPercentage,
  })? callback;

  const RealTimeSentenceHighlighter({
    super.key,
    required this.actualText,
    required this.userSentences,
    required this.highlightCorrectColor,
    required this.highlightWrongColor,
    required this.defaultTextColor,
    this.fontSize = 18,
    this.lineSpacing = 1.5,
    this.callback,
  });

  List<String> splitIntoSentences(String text) {
    return text
        .split(RegExp(r'[.!?]+\s*'))
        .where((s) => s.trim().isNotEmpty)
        .toList();
  }

  List<String> splitIntoWords(String sentence) {
    return sentence.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  }

  List<TextSpan> buildRichText() {
    final actualSentences = splitIntoSentences(actualText);
    List<TextSpan> spans = [];

    for (int i = 0; i < actualSentences.length; i++) {
      final actualWords = splitIntoWords(actualSentences[i]);

      // Only highlight words if user has spoken this sentence
      List<String> userWords =
          (i < userSentences.length) ? splitIntoWords(userSentences[i]) : [];

      int correct = 0;
      int wrong = 0;

      for (int j = 0; j < actualWords.length; j++) {
        final actualWord = actualWords[j];
        Color color = defaultTextColor;

        if (j < userWords.length) {
          if (actualWord.toLowerCase() == userWords[j].toLowerCase()) {
            color = highlightCorrectColor;
            correct++;
          } else {
            color = highlightWrongColor;
            wrong++;
          }
        }

        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            height: lineSpacing,
          ),
        ));
      }

      spans.add(const TextSpan(text: "\n"));

      // Callback per sentence
      if (callback != null && userWords.isNotEmpty) {
        double completion =
            actualWords.isNotEmpty ? correct / actualWords.length : 0;
        callback!(
          correctWords: correct,
          wrongWords: wrong,
          currentSentenceIndex: i,
          isSentenceCompleted: completion >= 0.9,
          totalSentences: actualSentences.length,
          sentenceCompletionPercentage: completion * 100,
        );
      }
    }

    return spans;
  }

  @override
  Widget build(BuildContext context) {
    return RichText(
      textAlign: TextAlign.center,
      text: TextSpan(children: buildRichText()),
    );
  }
}

class BuildRealTimeHighlightedTextV2 extends StatefulWidget {
  const BuildRealTimeHighlightedTextV2({
    super.key,
    required this.originalParagraph,
    required this.endOfScreen,
    required this.userSpokenWords,
    required this.sentenceIndex,
    required this.joinedTextWidget,
    required this.callback,
    required this.highlightCorrectColor,
    required this.highlightWrongColor,
    required this.defaultTextColor,
    required this.fontSize,
    this.textAlign = TextAlign.left,
    this.shouldAutoComplete = false,
  });

  final String originalParagraph;
  final double endOfScreen;
  final String userSpokenWords;
  final int sentenceIndex;
  final RichText joinedTextWidget;
  final Function({
    required RichText txtWidget,
    required List<int> correctIndex,
    required List<int> incorrectIndex,
  }) callback;
  final Color highlightCorrectColor;
  final Color highlightWrongColor;
  final Color defaultTextColor;
  final double fontSize;
  final TextAlign textAlign;
  final bool shouldAutoComplete;

  @override
  State<BuildRealTimeHighlightedTextV2> createState() =>
      _BuildRealTimeHighlightedTextV2State();
}

class _BuildRealTimeHighlightedTextV2State
    extends State<BuildRealTimeHighlightedTextV2> {
  RichText _joinedTextWidget = RichText(
    text: TextSpan(text: ""),
  );
  bool _hasProcessedCurrentSentence = false;
  int _lastProcessedIndex = -1;
  String _lastUserSpokenWords = "";
  bool _lastAutoCompleteState = false;
  RichText? _cachedResult;

  bool _callbackScheduled = false;

  final fontWeight = FontWeight.w400;
  final lineHeight = 1.5;

  @override
  void initState() {
    super.initState();
    _joinedTextWidget = widget.joinedTextWidget;
    _lastProcessedIndex = widget.sentenceIndex;
    _lastUserSpokenWords = widget.userSpokenWords;
    _lastAutoCompleteState = widget.shouldAutoComplete;
  }

  @override
  void didUpdateWidget(BuildRealTimeHighlightedTextV2 oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.sentenceIndex != widget.sentenceIndex) {
      _hasProcessedCurrentSentence = false;
      _callbackScheduled = false;
      _lastProcessedIndex = widget.sentenceIndex;
      _lastUserSpokenWords = widget.userSpokenWords;
      _lastAutoCompleteState = widget.shouldAutoComplete;
      _joinedTextWidget = widget.joinedTextWidget;
      _cachedResult = null;
      log("🔄 Sentence changed: ${oldWidget.sentenceIndex} → ${widget.sentenceIndex}");
    } else if (oldWidget.userSpokenWords != widget.userSpokenWords) {
      _lastUserSpokenWords = widget.userSpokenWords;

      if (!_callbackScheduled) {
        _cachedResult = null;
      }
    } else if (oldWidget.shouldAutoComplete != widget.shouldAutoComplete) {
      _lastAutoCompleteState = widget.shouldAutoComplete;
      if (widget.shouldAutoComplete &&
          !_hasProcessedCurrentSentence &&
          !_callbackScheduled) {
        _cachedResult = null;
      }
    } else if (oldWidget.joinedTextWidget != widget.joinedTextWidget) {
      _joinedTextWidget = widget.joinedTextWidget;
    }
  }

  List<String> _splitIntoSentences(String text) {
    RegExp exp = RegExp(r'[^.]+\.');
    List<String> sentences =
        exp.allMatches(text).map((m) => m.group(0)!.trim()).toList();
    return sentences;
  }

  String _cleanText(String text) {
    return text.replaceAll(RegExp(r'[^\w\s]'), '').toLowerCase().trim();
  }

  double _wordSimilarity(String word1, String word2) {
    if (word1.length <= 3 || word2.length <= 3) {
      return word1 == word2 ? 1.0 : 0.0;
    }

    List<List<int>> dp = List.generate(
      word1.length + 1,
      (_) => List.filled(word2.length + 1, 0),
    );

    for (int i = 0; i <= word1.length; i++) {
      dp[i][0] = i;
    }

    for (int j = 0; j <= word2.length; j++) {
      dp[0][j] = j;
    }

    for (int i = 1; i <= word1.length; i++) {
      for (int j = 1; j <= word2.length; j++) {
        int cost = word1[i - 1] == word2[j - 1] ? 0 : 1;
        dp[i][j] = [dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost]
            .reduce((a, b) => a < b ? a : b);
      }
    }

    int distance = dp[word1.length][word2.length];
    int maxLength = word1.length > word2.length ? word1.length : word2.length;
    return 1.0 - (distance / maxLength);
  }

  double _checkFirstAndSecondWords({
    required String spokenWord,
    required List<String> wordList,
  }) {
    String combinedWord = wordList.join('');
    double data =
        _wordSimilarity(_cleanText(spokenWord), _cleanText(combinedWord));
    return data;
  }

  RichText compareSentence({
    required String userSpoken,
    required String actual,
    required Color highlightCorrectColor,
    required Color highlightWrongColor,
    required Color defaultTextColor,
    required double fontSize,
    required FontWeight fontWeight,
    required double lineHeight,
    required TextAlign textAlign,
    bool highlightOnlyWhenUserSpoken = true,
    required Function(bool) callBack,
    List<int>? skippedIndices,
    required bool shouldAutoComplete,
  }) {
    List<String> userWords = userSpoken.trim().split(RegExp(r'\s+'));
    List<String> actualWords = actual.trim().split(RegExp(r'\s+'));
    List<TextSpan> spans = [];

    int processedWords = 0;
    int spokenWordIndex = 0;
    int actualWordIndex = 0;

    while (actualWordIndex < actualWords.length) {
      String spokenWord =
          spokenWordIndex < userWords.length ? userWords[spokenWordIndex] : "";
      String actualWord = actualWords[actualWordIndex];
      String? secondWord = (actualWordIndex + 1 < actualWords.length)
          ? actualWords[actualWordIndex + 1]
          : null;

      bool wordProcessed = false;

      if (spokenWord.isEmpty && shouldAutoComplete) {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: Colors.black54,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
            decoration: TextDecoration.none,
          ),
        ));

        if (skippedIndices != null) {
          skippedIndices.add(actualWordIndex);
        }

        actualWordIndex++;
        continue;
      }

      if (spokenWord.isEmpty) {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: defaultTextColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        actualWordIndex++;
        continue;
      }

      if (_wordSimilarity(_cleanText(spokenWord), _cleanText(actualWord)) >
          0.70) {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: highlightCorrectColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;
        actualWordIndex++;
        spokenWordIndex++;
        wordProcessed = true;
      } else if (secondWord != null &&
          _checkFirstAndSecondWords(
                spokenWord: spokenWord,
                wordList: [actualWord, secondWord],
              ) >
              0.45) {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: highlightCorrectColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;

        spans.add(TextSpan(
          text: "$secondWord ",
          style: TextStyle(
            color: highlightCorrectColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;

        actualWordIndex += 2;
        spokenWordIndex++;
        wordProcessed = true;
      } else if (actualWordIndex + 1 < actualWords.length &&
          _wordSimilarity(_cleanText(spokenWord),
                  _cleanText(actualWords[actualWordIndex + 1])) >
              0.70) {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: highlightWrongColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;

        spans.add(TextSpan(
          text: "${actualWords[actualWordIndex + 1]} ",
          style: TextStyle(
            color: highlightCorrectColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;

        actualWordIndex += 2;
        spokenWordIndex++;
        wordProcessed = true;
      } else {
        spans.add(TextSpan(
          text: "$actualWord ",
          style: TextStyle(
            color: highlightWrongColor,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ));
        processedWords++;
        actualWordIndex++;
        spokenWordIndex++;
        wordProcessed = true;
      }
    }

    bool isComplete =
        processedWords >= actualWords.length || shouldAutoComplete;
    callBack(isComplete);

    return RichText(
      text: TextSpan(children: spans),
      textAlign: textAlign,
    );
  }

  RichText combineRichText({
    required RichText totalText,
    required RichText currentText,
    required TextAlign textAlign,
  }) {
    TextSpan totalTxt = totalText.text as TextSpan;
    TextSpan currentTxt = currentText.text as TextSpan;

    return RichText(
      text: TextSpan(
        children: [
          totalTxt,
          currentTxt,
        ],
      ),
      textAlign: textAlign,
    );
  }

  void extractWordColorIndices({
    required RichText richText,
    required Color highlightCorrectColor,
    required Color highlightWrongColor,
    required List<int> correctIndex,
    required List<int> incorrect,
  }) {
    TextSpan rootSpan = richText.text as TextSpan;
    int wordCounter = 0;

    void traverse(TextSpan span) {
      if (span.text != null) {
        List<String> words = span.text!.trim().split(RegExp(r'\s+'));
        for (String word in words) {
          if (word.isEmpty) continue;
          final spanColor = span.style?.color;

          if (spanColor == highlightCorrectColor) {
            correctIndex.add(wordCounter);
          } else if (spanColor == highlightWrongColor) {
            incorrect.add(wordCounter);
          }
          wordCounter++;
        }
      }

      if (span.children != null) {
        for (InlineSpan child in span.children!) {
          if (child is TextSpan) traverse(child);
        }
      }
    }

    traverse(rootSpan);
  }

  @override
  Widget build(BuildContext context) {
    if (_callbackScheduled && widget.sentenceIndex == _lastProcessedIndex) {
      log("Using cached result - callback already scheduled for sentence ${widget.sentenceIndex}");
      return Padding(
          padding: EdgeInsets.only(top: widget.endOfScreen),
          child: _cachedResult ?? widget.joinedTextWidget);
    }

    if (_hasProcessedCurrentSentence &&
        _lastProcessedIndex == widget.sentenceIndex &&
        _cachedResult != null) {
      return Padding(
          padding: EdgeInsets.only(top: widget.endOfScreen),
          child: _cachedResult!);
    }

    RichText joinedTextWidget = widget.joinedTextWidget;
    bool moveToNext = false;
    List<int> skippedIndices = [];

    List<String> totalParagraphDataList =
        _splitIntoSentences(widget.originalParagraph);

    if (widget.sentenceIndex >= totalParagraphDataList.length) {
      log("Sentence index out of bounds: ${widget.sentenceIndex} >= ${totalParagraphDataList.length}");
      return Padding(
        padding: EdgeInsets.only(top: widget.endOfScreen),
        child: joinedTextWidget,
      );
    }

    RichText currentTextWidget = compareSentence(
        defaultTextColor: widget.defaultTextColor,
        actual: totalParagraphDataList[widget.sentenceIndex],
        userSpoken: widget.userSpokenWords,
        fontSize: widget.fontSize,
        highlightCorrectColor: widget.highlightCorrectColor,
        highlightWrongColor: widget.highlightWrongColor,
        fontWeight: fontWeight,
        lineHeight: lineHeight,
        textAlign: widget.textAlign,
        skippedIndices: skippedIndices,
        shouldAutoComplete: widget.shouldAutoComplete,
        callBack: (val) => moveToNext = val);

    joinedTextWidget = combineRichText(
        currentText: currentTextWidget,
        totalText: joinedTextWidget,
        textAlign: widget.textAlign);

    List<String> sublist =
        widget.sentenceIndex + 1 < totalParagraphDataList.length
            ? totalParagraphDataList.sublist(widget.sentenceIndex + 1)
            : [];
    String remainingJoinedText =
        sublist.map((s) => s.replaceAll('.', '. ')).join();

    RichText highlightedResult = combineRichText(
        totalText: joinedTextWidget,
        textAlign: widget.textAlign,
        currentText: RichText(
          text: TextSpan(
            text: remainingJoinedText,
            style: TextStyle(
              color: widget.defaultTextColor,
              fontSize: widget.fontSize,
              fontWeight: fontWeight,
              height: lineHeight,
            ),
          ),
          textAlign: widget.textAlign,
        ));

    List<int> correctIndex = [];
    List<int> incorrectIndex = [];

    extractWordColorIndices(
      richText: highlightedResult,
      highlightCorrectColor: widget.highlightCorrectColor,
      highlightWrongColor: widget.highlightWrongColor,
      correctIndex: correctIndex,
      incorrect: incorrectIndex,
    );

    incorrectIndex.addAll(skippedIndices);

    if (moveToNext && !_hasProcessedCurrentSentence && !_callbackScheduled) {
      log(" Sentence ${widget.sentenceIndex} COMPLETE - Triggering callback (Skipped: ${skippedIndices.length})");
      _hasProcessedCurrentSentence = true;
      _callbackScheduled = true;
      _cachedResult = highlightedResult;

      widget.callback(
          correctIndex: correctIndex,
          incorrectIndex: incorrectIndex,
          txtWidget: joinedTextWidget);
    } else if (moveToNext &&
        (_hasProcessedCurrentSentence || _callbackScheduled)) {
      log(" Sentence ${widget.sentenceIndex} complete but callback already triggered (processed: $_hasProcessedCurrentSentence, scheduled: $_callbackScheduled)");
    }

    return Padding(
        padding: EdgeInsets.only(top: widget.endOfScreen),
        child: highlightedResult);
  }
}
