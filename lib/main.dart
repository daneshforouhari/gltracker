/*
 * Dec 7, 2026
 * Many fixes: using spatial wrapping(Serving size, Calories), serving size output, ...
 * Does not handle:
 * - multi-column labels
 * - sanity checking
 * - multi(language) labels
 * Enchnaced some of the regexes (whihc fixed errors using RipVan Wafels)
 * There are stil issues with OCR misspellings, missing characters,...
 * This version of the code is the first (cleaned up) version that works on iOS
 * It also display 'Always consult with ...' 
 * Since none of the earlier code changes fixed the iOS image handling, we are
 * going to try file-based approach for storing the image file
 * This version still had issues with iOS capturing an image:
 * - Three differenet solutions were applied between Oct 17 - Nov 2, but no luck
 * - The last code changes were being applied on Oct 24th
 * The .apk for this source was successfully uploaded to Firenase App hosting
 * This version seems to work fully on Pixel9a. More testing should be good
 * Uses Joel's latest GLY icon/image
 * This version will become the code base for addin iOS-related changes
 * Note: This version does not handle multi-colum Nutrion Table format
 * Additional improvements in this version:
 * - Major optimized prespetive warp code: execution time reduced from 190millis to 60millis
 * Major perf improvements by using new sharpening and cylinderical warp codes
 * - Compbined grayscaling and sharpening saves at least 250 millis
 * - Sharpening: Slashed from 1,000ms to ~350ms 
 * - Cylindrical Flattening: Slashed from 212ms to 91ms
 * - Total savings so far: Over 770 millis
 * - Replacing the call to compute() with Isolate.run() shaved down 15%
 *
 * This code is all Google LLM created. The best version yet.
 * It creates a home page, uses a visual guide rectangle for taking a better picture, and displays OCR's text results
 * It outputs the results back on the homepage
 * Added the dashboard/gauge to the home page
 * Added "X" exit,  GLC logo to the home page
 * OCR still generates misspellings
 * Changed the code such
 * - serving info remains inside parenthesis
 * - not to convert sugar to s0gar
 * - gg -> 9g; bg -> 6g
 * - 334 -> 33g
 * - sservings -> servings
 * - tg -> 8g
 * - &o -> 8g 
 *
 * TODO:
 * - process the OCR output as textLines instead of using a string buffer.
 *   this should solve the problem with multi-column food labels 
 * - how to deal with OCR misspellings:  toal -> total and $3g -> 33g
 */


import 'dart:core';
import 'dart:math' as math;
import 'dart:ui';
import 'dart:isolate';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:auto_size_text/auto_size_text.dart';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:syncfusion_flutter_gauges/gauges.dart';

import 'dart:io';
import 'package:path_provider/path_provider.dart';


class _SpatialBand {
  double start;
  double end;
  final List<TextLine> lines = [];

  _SpatialBand(this.start, this.end, TextLine firstLine) {
    lines.add(firstLine);
  }

  void add(TextLine line, double lineStart, double lineEnd) {
    lines.add(line);
    start = math.min(start, lineStart);
    end = math.max(end, lineEnd);
  }
}

double _compute1DIoU(double s1, double e1, double s2, double e2) {
  final overlap = math.max(0.0, math.min(e1, e2) - math.max(s1, s2));
  if (overlap <= 0) return 0.0;
  final union = math.max(e1, e2) - math.min(s1, s2);
  return union > 0 ? overlap / union : 0.0;
}

List<List<TextLine>> groupLinesIntoRowsWithIoU(
  RecognizedText recognizedText, {
  double iouThreshold = 0.4,
}) {
  final allLines = <TextLine>[];
  for (final block in recognizedText.blocks) {
    allLines.addAll(block.lines);
  }
  if (allLines.isEmpty) return [];

  // 1. Determine median text angle across all detected lines
  final angles = allLines.map((l) => l.angle ?? 0.0).toList()..sort();
  final double medianAngle = angles[angles.length ~/ 2];

  // 2. Fallback check if ML Kit leaves angle at 0/null despite vertical bounding boxes
  int verticalBoxes = 0;
  for (final line in allLines) {
    if (line.boundingBox.height > line.boundingBox.width * 1.5) {
      verticalBoxes++;
    }
  }
  final bool isVerticallyOriented =
      (medianAngle.abs() > 45 && medianAngle.abs() < 135) ||
      (medianAngle == 0.0 && verticalBoxes > allLines.length / 2);

  // Case A: Rotated ~ +90° clockwise (e.g., Cadbury frame: angle ~ +90°)
  // Visual top-to-bottom runs RIGHT-TO-LEFT; visual left-to-right runs TOP-TO-BOTTOM
  if (isVerticallyOriented && medianAngle >= 0) {
    final sorted = List<TextLine>.from(allLines)
      ..sort((a, b) => b.boundingBox.right.compareTo(a.boundingBox.right));

    final List<_SpatialBand> rows = [];
    for (final line in sorted) {
      final box = line.boundingBox;
      _SpatialBand? bestRow;
      double bestIoU = 0.0;

      for (final row in rows) {
        final iou = _compute1DIoU(row.start, row.end, box.left, box.right);
        if (iou >= iouThreshold && iou > bestIoU) {
          bestIoU = iou;
          bestRow = row;
        }
      }

      if (bestRow != null) {
        bestRow.add(line, box.left, box.right);
      } else {
        rows.add(_SpatialBand(box.left, box.right, line));
      }
    }

    rows.sort((a, b) => b.end.compareTo(a.end));
    return rows.map((row) {
      return List<TextLine>.from(row.lines)
        ..sort((a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));
    }).toList();
  }

  // Case B: Rotated ~ -90° counterclockwise (angle ~ -90°)
  // Visual top-to-bottom runs LEFT-TO-RIGHT; visual left-to-right runs BOTTOM-TO-TOP
  if (isVerticallyOriented && medianAngle < 0) {
    final sorted = List<TextLine>.from(allLines)
      ..sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));

    final List<_SpatialBand> rows = [];
    for (final line in sorted) {
      final box = line.boundingBox;
      _SpatialBand? bestRow;
      double bestIoU = 0.0;

      for (final row in rows) {
        final iou = _compute1DIoU(row.start, row.end, box.left, box.right);
        if (iou >= iouThreshold && iou > bestIoU) {
          bestIoU = iou;
          bestRow = row;
        }
      }

      if (bestRow != null) {
        bestRow.add(line, box.left, box.right);
      } else {
        rows.add(_SpatialBand(box.left, box.right, line));
      }
    }

    rows.sort((a, b) => a.start.compareTo(b.start));
    return rows.map((row) {
      return List<TextLine>.from(row.lines)
        ..sort((a, b) => b.boundingBox.bottom.compareTo(a.boundingBox.bottom));
    }).toList();
  }

  // Case C: Standard upright orientation (~0° — existing iOS/upright path untouched)
  final sortedLines = List<TextLine>.from(allLines)
    ..sort((a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));

  final List<_SpatialBand> rows = [];
  for (final line in sortedLines) {
    final box = line.boundingBox;
    _SpatialBand? bestRow;
    double bestIoU = 0.0;

    for (final row in rows) {
      final iou = _compute1DIoU(row.start, row.end, box.top, box.bottom);
      if (iou >= iouThreshold && iou > bestIoU) {
        bestIoU = iou;
        bestRow = row;
      }
    }

    if (bestRow != null) {
      bestRow.add(line, box.top, box.bottom);
    } else {
      rows.add(_SpatialBand(box.top, box.bottom, line));
    }
  }

  rows.sort((a, b) => a.start.compareTo(b.start));
  return rows.map((row) {
    return List<TextLine>.from(row.lines)
      ..sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
  }).toList();
}

late List<CameraDescription> _cameras;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _cameras = await availableCameras();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nutrition Facts Scanner',
      theme: ThemeData(
        primarySwatch: Colors.green,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class SpatialRow {
  Rect boundingBox;
  final List<TextLine> lines;

  SpatialRow({
    required this.boundingBox,
    required this.lines,
  });
}

// UPDATED HOME PAGE (Now tracks and displays the OCR result)
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

//typedef DisplayInfo = (String glText, Colors glTextColor, num glVal);
typedef DisplayInfo = (String , Color, double);

class _HomePageState extends State<HomePage> {

  DisplayInfo _ocrDisplayResult = ('Tap the button below to scan.', Colors.white, 0.0);

  Future<void> _navigateToScanner() async {
    //Open the scanner and wait for it to pass back the final text result string

    final DisplayInfo? scannedText = await Navigator.of(context).push<DisplayInfo>(
      MaterialPageRoute(builder: (context) => const CameraScannerPage()),
    );

    // If the user completed a scan successfully, update the dashboard UI
    if (scannedText != null && mounted) {
      setState(() {
        _ocrDisplayResult = scannedText;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final int dynamicMaxLines = _ocrDisplayResult.$1.split('\n').length;
    return Scaffold(
      appBar: AppBar(
        leading: CloseButton( //displays an X symbol. Clicking on the symbol causes the app to exit
           onPressed: () => SystemNavigator.pop(),
        ),
        title: Text(
          'Glycemic Load Tracker',
          style: TextStyle(
                    fontSize: MediaQuery.of(context).size.width * 0.05,  //text size
                    fontWeight: FontWeight.bold,  //text weight
                    color: Colors.blue,          //text color
                 ),
          ),
        centerTitle: true,              //center the text in the appBar
        backgroundColor: Colors.white,  //appBar's background color
        actions: [
          Padding(
            padding: EdgeInsets.all(8.0),
            child: Image.asset('assets/images/glt.jpg'), //update pub*.yaml, if you change the file name
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
/***Place for paid Ad?
            const Icon(Icons.analytics_outlined, size: 60, color: Colors.green),
            const SizedBox(height: 16),
            const Text(
              "Nutrition Label Analyzer",
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
END***/

            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _navigateToScanner,
              icon: const Icon(Icons.camera_alt),
              label: const Text('Scan Nutrition Label'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                textStyle: const TextStyle(fontSize: 18),
              ),
            ),

            // Displays the gauge/dashboard
            SizedBox(height: 30),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 300,
                  height: 300,
                  child: SfRadialGauge(
                    axes: <RadialAxis> [
                      RadialAxis(
                        minimum: 0,
                        maximum: 100,
                        ranges: <GaugeRange>[
                          GaugeRange(startValue: 0, endValue: 10, color: Colors.green),
                          GaugeRange(startValue: 11, endValue: 19, color: Colors.orange),
                          GaugeRange(startValue: 20, endValue: 100, color: Colors.red),
                        ],
                        pointers: <GaugePointer>[
                          NeedlePointer(value: _ocrDisplayResult.$3),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ), //Row

            // Displays the live OCR output block directly inside the Home screen workspace
            Expanded(
              child: Card(
                elevation: 2,
                color: Colors.grey.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: AutoSizeText(
                    _ocrDisplayResult.$1,
                    style: TextStyle(fontSize:MediaQuery.of(context).size.width * 0.05, color:_ocrDisplayResult.$2, fontWeight:FontWeight.bold),
                    minFontSize: 10,
                    stepGranularity: 1,
                    maxLines: dynamicMaxLines,
                    overflow: TextOverflow.ellipsis, //fallback if it still won't fit at minFontSize
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --- CAMERA VIEW SCREEN ---
class CameraScannerPage extends StatefulWidget {
  const CameraScannerPage({super.key});

  @override
  State<CameraScannerPage> createState() => _CameraScannerPageState();
}

class _CameraScannerPageState extends State<CameraScannerPage> {
  CameraController? _controller;
  final NutritionScanner _scanner = NutritionScanner();
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    _initializeCamera();
  }

  void _initializeCamera() {
    if (_cameras.isEmpty) return;
    _controller = CameraController(_cameras[0], ResolutionPreset.high, enableAudio: false);
    _controller!.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _captureAndScan() async {
    if (_controller == null || !_controller!.value.isInitialized || _isProcessing) return;

    setState(() { _isProcessing = true; });

    try {
      final XFile rawImageFile = await _controller!.takePicture();
      Uint8List originalBytes = await rawImageFile.readAsBytes();

      final result = await _scanner.analyzeBytes(originalBytes);
      
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e")));
      setState(() { _isProcessing = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null || !_controller!.value.isInitialized) {
      return const Scaffold(backgroundColor: Colors.black, body: Center(child: CircularProgressIndicator(color: Colors.white)));
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: _controller!.value.previewSize?.height ?? 1080,
                height: _controller!.value.previewSize?.width ?? 1920,
                child: CameraPreview(_controller!),
              ),
            ),
          ),
          Positioned.fill(child: const CameraFramingOverlay()),
          SafeArea(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  margin: const EdgeInsets.all(16),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                  child: const Text("Align Label Inside Box", style: TextStyle(color: Colors.white, fontSize: 16), textAlign: TextAlign.center),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24.0),
                   child: FloatingActionButton(
                          onPressed: _captureAndScan,
                          backgroundColor: Colors.white,
                          child: const Icon(Icons.camera_alt, color: Colors.black),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CameraFramingOverlay extends StatelessWidget {
  const CameraFramingOverlay({super.key});
  @override
  Widget build(BuildContext context) { return CustomPaint(painter: _FramingPainter()); }
}

class _FramingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final backgroundPaint = Paint()..color = Colors.black.withValues(alpha: 0.5);
    final boxPaint = Paint()..color = Colors.green..style = PaintingStyle.stroke..strokeWidth = 3.0;
    final double boxWidth = size.width * 0.75;
    final double boxHeight = size.height * 0.55;
    final double left = (size.width - boxWidth) / 2;
    final double top = (size.height - boxHeight) / 2;
    final RRect targetRect = RRect.fromRectAndRadius(Rect.fromLTWH(left, top, boxWidth, boxHeight), const Radius.circular(12));
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawRect(Offset.zero & size, backgroundPaint);
    canvas.drawRRect(targetRect, Paint()..blendMode = BlendMode.clear);
    canvas.restore();
    canvas.drawRRect(targetRect, boxPaint);
  }
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
num getAmount(String first_word, [bool trailing_g = true ] ) {
  /* if the amount of nutrient is less than 1, the label could have
   * some text like this:  Total Carb. less than 1g.
   * Check for misspellings for 'less', and if found, return 1.
   */
  final LessRegex = RegExp(r'\b[l1i]e[s5\$]{1,2}(?!\w)');
  //print("XXXXXfirst_word=X${first_word}X");
  if (LessRegex.hasMatch(first_word)) {
    return 1;
  }

  String num_str;
  num amount = -1;

  final weightRegex = RegExp(r'\s*(\d+(?:\.\d+)?)\s*(?:g|ml|m1|nl|n1)?\s*',);
  final token_match = weightRegex.firstMatch(first_word);

  //look for a nummeric value followed by one or more non-digit chars, e.g. '0.5gx.' due to OCR
  if (token_match != null) {
    //extract the number from the beginning of the token
    Match? num_match = RegExp(r'^\d+(?:\.\d+)?').firstMatch(token_match.group(0)?? " ");
    num_str = num_match?.group(0) ?? " ";
    amount = num.parse(num_str);
  } else { //invalid token due to OCR
    Match? invalid_token = RegExp(r'^\d+(?:\.\d+)?').firstMatch(first_word);
    if (invalid_token != null) { //invalid token is a number
      num_str = invalid_token.group(0)!;
      //if the number has more than one digit and the last digit is a '9','0','6', or '8',
      //chances are the last digit was actually a 'g' which got misspelled by OCR.
      if ( num_str.length > 1 && trailing_g == true && '90684'.contains(num_str[num_str.length - 1]) ) {
        amount = num.parse(num_str.substring(0, num_str.length-1));
      } else {
        amount = num.parse(num_str);
      }
    }
  }
  return amount;
}

class NutritionScanner {
  /// Entry point to pass bytes directly to the cross-platform background processing pipeline
  Future<DisplayInfo> analyzeBytes(Uint8List originalBytes) async {
    final bool isAndroid = defaultTargetPlatform == TargetPlatform.android;

    // 1) DECLARE + INITIALIZE the rootToken variable on the main thread
    final RootIsolateToken rootToken = RootIsolateToken.instance!;

    final inputData = NutritionPipelineInput(
      originalBytes: originalBytes,
      isAndroidPlatform: isAndroid,
    );

    // 2) PASS the rootToken to Isolate.run along with your function execution
    InputImage? inputImage = await Isolate.run(
      () {
        // 3) CHECK FOR ENSURING INITIALIZATION right as the closure evaluates
        BackgroundIsolateBinaryMessenger.ensureInitialized(rootToken);
        return _runBackgroundEnhancements(inputData);
      },
    );

    if (inputImage == null) throw Exception("Image processing failed.");

    final textRecognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final RecognizedText recognizedText = await textRecognizer.processImage(inputImage);
    await textRecognizer.close();

    String glText = ""; Color glTextColor = Colors.white; double glVal = 0.0;

    if (recognizedText.text.isEmpty) {
      //DO WE NEED THIS? setState(() {
        //_isProcessing = false;
        glText = "No text dedected in the image.\nRescan Nutrition Label.";
        glTextColor = Colors.red;
        glVal = 0.0;
       //END });
       return (glText, glTextColor, glVal);
    };

/***WAS
List<List<TextLine>> groupLinesIntoRowsWithIoU(
  RecognizedText visionText, {
  double overlapThreshold = 0.45, // Requires at least 45% vertical overlap
}) {
  // 1. Flatten all lines from all blocks
  final allLines = visionText.blocks.expand((block) => block.lines).toList();
  if (allLines.isEmpty) return [];

  // 2. Sort by the top coordinate to process top-to-bottom
  final sortedLines = List<TextLine>.from(allLines)
    ..sort((a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));

  final List<SpatialRow> rows = [];

  for (final line in sortedLines) {
    final box = line.boundingBox;
    bool placed = false;

    // 3. Check if this line vertically overlaps enough with an existing row
    for (final row in rows) {
      final rowBox = row.boundingBox;

      // Calculate the vertical intersection bounds
      final double intersectionTop = max(box.top, rowBox.top);
      final double intersectionBottom = min(box.bottom, rowBox.bottom);
      final double intersectionHeight = max(0.0, intersectionBottom - intersectionTop);

      if (intersectionHeight > 0) {
        // Calculate the vertical union height
        final double unionTop = min(box.top, rowBox.top);
        final double unionBottom = max(box.bottom, rowBox.bottom);
        final double unionHeight = unionBottom - unionTop;

        // Vertical Intersection over Union (vIoU)
        final double vIoU = intersectionHeight / unionHeight;

        if (vIoU >= overlapThreshold) {
          row.lines.add(line);
          // Expand the row's bounding box to encompass the new line
          row.boundingBox = rowBox.expandToInclude(box);
          placed = true;
          break;
        }
      }
    }

    // Create a new row if it didn't fit existing ones
    if (!placed) {
      rows.add(SpatialRow(boundingBox: box, lines: [line]));
    }
  }
 // 4. Sort each row horizontally from left to right
  return rows.map((row) {
    return List<TextLine>.from(row.lines)
      ..sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
  }).toList();

}
WAS***/
    
    final StringBuffer combinedText = StringBuffer();
final stopwatch = Stopwatch()..start();
    final llt = groupLinesIntoRowsWithIoU(recognizedText);
stopwatch.stop();
print('####STOPWATCH: Elapsed (Duration): ${stopwatch.elapsed}');
print('####STOPWATCH: Elapsed (ms): ${stopwatch.elapsedMilliseconds} ms');
print('####STOPWATCH: Elapsed (μs): ${stopwatch.elapsedMicroseconds} μs');
    for (int i = 0; i < llt.length; i++) {
      for (int j = 0; j < llt[i].length; j++) {
        //print('=====>Row $i, Col $j: ${llt[i][j].text}');
        //print('=====>Row $i, Col $j: ${llt[i][j].text} | box: ${llt[i][j].boundingBox}');
        print('=====>Row $i, Col $j: ${llt[i][j].text} | angle: ${llt[i][j].angle}');
        combinedText.write('${llt[i][j].text} ');
      }
    };

    String originalText = combinedText.toString();
    print("XXXX${originalText}XXXX\n");

    String lowerText = combinedText.toString().replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    //print("XXXX${lowerText}XXXX\n");
        //correcting OCR mistakes
        final sizeRegex =  RegExp(r'\b[s5z2][i1l|!]*[zr2s5][e3c]\b');

        final fatRegex = RegExp(r'\b[fep][a4o]t\b');

        //const String standardTotal = r'[t1ilrf][o0aqc][t1ilrf][aoeik][l1it]';
        const String standardTotal = r'[t1ilrf7jy+][o0aqc][t1ilrf][aoeik][l1it]';
   
        //matches the specific 4-letter compressed "ptal" variant safely
        const String compressedPtal = r'(?!pr[ou])p[t1ilrf][aoeik][l1it]';

        //combine them with an OR (|) group
        final totalRegex = RegExp(
          r'\b(?!pr)(?:' + standardTotal + '|' + compressedPtal + r')\b',
          caseSensitive: false,
        );

        final servingRegex = RegExp(r'\b(seving|sserving|erving)');
        final caloriesRegex = RegExp(r'\b[cgoque06(\[<\(]?a[l1i|][o0ce](?:ri|n|m)[e3c]s?\b');
   
        final dietaryRegex = RegExp(r'\b[doqbpua0cl][l1i|][e3c][t7f][a@o][r][yv]\b');
        final fiberRegex = RegExp(r' [feptr][i1l|t]?[bh6nvp][eco0][rni1]');
        final dietaryFiberRegex = RegExp(dietaryRegex.pattern + fiberRegex.pattern);

        final carbRegex = RegExp(r'[cgoque06\(\[<ld][a0o4e][rni1][bh6n]');

        final gramRegex1 = RegExp(r'(cg|dg|og|ug)\b');
        final gramRegex2 = RegExp(r'(lg|ig)\b');
        final gramRegex3 = RegExp(r'(&g|tg|&o)\b');
        final gramRegex4 = RegExp(r'(bg|sg)\b');

        final mlRegex1 = RegExp(r'(m|rn|nn|n|w|111|11)[l1i]\b');

        lowerText = lowerText
                    .replaceFirst(sizeRegex, 'size')
                    //.replaceAll(RegExp(r'\(|\)|%|,|\[|\]|{|}|\|'), ' ')
                    .replaceAll(RegExp(r'%|,|\|'), ' ')
                    .replaceAll(RegExp(r'\[|{'), '(') //replace [ and { with (
                    .replaceAll(RegExp(r'\]|}'), ')') //replace ] and } with )
                    .replaceAll(RegExp(r'\s{2,}'), ' ')
                    .replaceAll(servingRegex, 'serving')
                    .replaceAll(caloriesRegex, 'calories')
                    .replaceAll('thsp', 'tbsp')
                    .replaceAll('omg', '0mg')
                    .replaceAll('oml', '0ml')
                    .replaceAll('gg', '9g')
                    .replaceAll(gramRegex1, '0g')
                    .replaceAll(gramRegex2, '1g')
                    .replaceAll(gramRegex3, '8g')
                    .replaceAll(gramRegex4, '6g')
                    .replaceAll(mlRegex1, 'ml')
                    .replaceAll(totalRegex, 'total')
                    .replaceAll(fatRegex, 'fat')
                    .replaceFirst(carbRegex, 'carb')
                    .replaceFirst(dietaryFiberRegex, 'dietaryfiber')
                    ;


        print("\nZZZZ${lowerText.substring(4, lowerText.length)}ZZZZ");

        RegExp delimiters = RegExp(r'\s');
        RegExp pat =  RegExp(r'$^'); //no match
        RegExpMatch? match = null;

        String serving_info = 'Serving size not found';
        num cals = -1; String cals_info = '';
        num fat = -1; String fat_info = '';
        num carbs = -1; String carbs_info = '';
        num fiber = -1; String fiber_info = '';
        num protein = -1; String protein_info = '';
   
        //process serving size
        String serving_size = "not found";
        pat = RegExp(r'serv(.*) size');
        match = pat.firstMatch(lowerText);
   
/***WAS
        if (match != null) {
          String rest = lowerText.substring(match.end);
          /*
           split the rest of string
           extract splitted[3]
           if the last char of splitted[3] is '9|0|6|8', replace it with a 'g'
           serving_info = splitted[1]+splitted[2]+splitted[3]
          */
          List<String> splitted = rest.split(delimiters);
          print("@@@@@@@@@@splitted[0]=X${splitted[0]}X");
          print("@@@@@@@@@@splitted[1]=X${splitted[1]}X");
          print("@@@@@@@@@@splitted[2]=X${splitted[2]}X");
          print("@@@@@@@@@@splitted[3]=X${splitted[3]}X");
          if ('90684'.contains(splitted[3][splitted[3].length-1])) {
            serving_size = splitted[3].replaceRange(splitted[3].length-1, null, "g");
          } else {
            serving_size = splitted[3];
          }
          if (RegExp(r'^\d+').firstMatch(serving_size) == null) {
            //if serving size token is missing, serving_size gets set to a non-numeric string
            serving_size = "not found";
          } else {
            //the serving sz could be in 'g' or 'ml'. We can't tell the if the  unit is missing due to OCR
            //serving_size = "${splitted[1]} ${splitted[2]} (${serving_size})";
            //splitted1 & 2 could be misspeled due to OCR
            serving_size = "${serving_size}";
          }
        }
WAS***/
        if (match != null) {
          /*
            handling cases such as
              'serving size 1/2 cup (40g) dry'
              'serving size 2 tbsp (30ml/1 f oz)'
          */
          String rest = lowerText.substring(match.end);
          // do lazy (not greedy) match to find the first match for '(number)'
          final sizeMatch = RegExp(r'\(\d+.*?\)').stringMatch(rest);
          if (sizeMatch != null) {
            String sz = sizeMatch.substring(1,sizeMatch.length-1);
            print("@@@@@@@@@@sz=X${sz}X");
            final firstSlash = sz.indexOf('/');
            if (firstSlash >= 1) {
              sz = sz.substring(0, firstSlash);
            }
            print("@@@@@@@@@@sz=X${sz}X");
            if ('90684'.contains(sz[sz.length-1])) {
              serving_size = sz.replaceRange(sz.length-1, null, "g");
            } else {
              serving_size = sz;
            }
            print("@@@@@@@@@@serving_size=X${serving_size}X");
          } else {
            serving_size = "not found";
          }
        }

        serving_info = 'Serving size ${serving_size}';

        //process calories
        pat = RegExp(r'\bcalories\b');
        match = pat.firstMatch(lowerText);
        if (match != null) {
          String rest = lowerText.substring(match.end);
          String first_word = rest.split(delimiters)[1];
          cals = getAmount(first_word, false); //no trailing g
          if (cals >= 0) {
            cals_info = 'Calories ${cals}'; //display cals if you can get the value
          }
        }

        //process carbs
        pat = RegExp(r'total carb(\.|[a-z]*)|carbohidratos totales');
        match = pat.firstMatch(lowerText);
        if (match != null) {
          String rest = lowerText.substring(match.end);
          String first_word = rest.split(delimiters)[1];
          carbs = getAmount(first_word);
        }
        carbs_info = 'Carbs ${carbs}g';

        //process fat
        pat = RegExp(r'total fat|grasa total');
        match = pat.firstMatch(lowerText);
        if (match != null) {
          String rest = lowerText.substring(match.end);

          String first_word = rest.split(delimiters)[1]; //should be a number followed by 'g'
          fat = getAmount(first_word);
        }
        fat_info = 'Fat ${fat}g';

        //process protein
        pat = RegExp(r'([prdfb91][rni1][o0aqu][t1ilfh][eco0][i1l|t][nmht])|rotein');
        match = pat.firstMatch(lowerText);
        if (match != null) {
          String rest = lowerText.substring(match.end);

          String first_word = rest.split(delimiters)[1]; //should be a number followed by 'g'
          //firstword must start with a number &  trailed by 'g', or junk char(s) due to OCR
          protein = getAmount(first_word);
        }
        protein_info = 'Protein ${protein}g';

        //process fiber
        pat = RegExp(r'dietaryfiber');
        match = pat.firstMatch(lowerText);
        if (match != null) {
          String rest = lowerText.substring(match.end);

          String first_word = rest.split(delimiters)[1]; //should be a number followed by 'g'
          //firstword must start with a number. The number could be trailed by 'g', or junk char(s) due to OCR
          fiber = getAmount(first_word);
        } else {
          int index = lowerText.indexOf('fiber');
          if (index == -1) {
            fiber = 0; //fiber is not listed if the amount is not significant (near 0)
          } else {
            //some labels don't include the word 'dietary'
            if ('fiber'.allMatches(lowerText).length == 1 ) {
              String rest = lowerText.substring(index+'fiber'.length);

              String first_word = rest.split(delimiters)[1]; //should be a number followed by 'g'
              //firstword must start with a number. The number could be trailed by 'g', or junk char(s) due to OCR
              fiber = getAmount(first_word);
            }
          }
        }
        fiber_info = 'Fiber ${fiber}g';

    if (protein < 0 || carbs < 0 || fat < 0 || fiber < 0) {
      List<String> invalidValues = [];
      if (protein < 0) invalidValues.add('Protein');
      if (fat < 0) invalidValues.add('Fat');
      if (carbs < 0) invalidValues.add('Carbs');
      if (fiber < 0) invalidValues.add('Fiber');

      //DO WE NEED calling setState()? setState(() {
        glText = "Failed to scan one/more nutrition values:\n$invalidValues.\nRescan the Nutrition Facts.";
        glTextColor = Colors.red;
        glVal = 00.0;
      //END });
      //FIX await FileImage(File(image.path)).evict();

    } else {
      glVal = ( (19.27 + 0.39*carbs -0.21*fat - 0.01*protein*protein - 0.01*fiber*fiber) * 10).truncateToDouble() / 10; // truncate to one decimal digit

      String status = '';
      switch (glVal) {
        case double val when val >=0.00 && val <=10.99:
          status = 'Low';
          glTextColor = Colors.green;
        case double val when val >=11.0 && val <=19.99:
          status = 'Medium';
          glTextColor = Colors.orange;
        case double val when val >=20.0:
          status = 'High';
          glTextColor = Colors.red;
       }

       glText = "${serving_info}\n${cals_info}\n${fat_info}, ${carbs_info}, ${fiber_info}, ${protein_info}\n${status} Glycemic Load ${glVal}";
       if (status == 'Medium') {
          glText = "${glText}\nPair with fiber/protein food";
       }
       glText = "${glText}\n\nAlways consult with your physician";

       /***DO WE NEED THIS? setState(() {
          _isProcessing = false;
       END });***/
       //FIX await FileImage(File(image.path)).evict();
     }

    return (glText, glTextColor, glVal);
  }
}

class NutritionPipelineInput {
  final Uint8List originalBytes;
  final bool isAndroidPlatform;
  final List<math.Point<double>>? customCorners; 

  NutritionPipelineInput({
    required this.originalBytes, 
    required this.isAndroidPlatform,
    this.customCorners,
  });
}

class PlatformMemoryImageResult {
  final String? imagePath;       // Used by iOS
  final Uint8List? bytesInMemory; // Used by Android

  PlatformMemoryImageResult({this.imagePath, this.bytesInMemory});
}

/// Runs entirely on a separate background thread core
Future<InputImage?> _runBackgroundEnhancements(NutritionPipelineInput input) async {
  img.Image? workingImage = img.decodeImage(input.originalBytes);
  if (workingImage == null) return null;

  // Optimizes the frame width to 1200 while scaling height automatically to keep aspect ratio
  if (workingImage.width > 1200) {
    workingImage = img.copyResize(workingImage, width: 1200);
  }

  //FIXME: Turn this into a function call?
  // STEP A+B: Grayscale + Sharpen passing through image pixels only once
  //final shsw = Stopwatch()..start();

  final int width = workingImage.width;
  final int height = workingImage.height;
  
  final sharpGrayImage = img.Image(
    width: width,
    height: height,
    numChannels: 1,
    format: img.Format.uint8,
  );
  
  for (int y = 1; y < height - 1; y++) {
    for (int x = 1; x < width - 1; x++) {
      // Fetch the raw color objects for center and neighbors
      final pCenter = workingImage.getPixel(x, y);
      final pTop    = workingImage.getPixel(x, y - 1);
      final pBottom = workingImage.getPixel(x, y + 1);
      final pLeft   = workingImage.getPixel(x - 1, y);
      final pRight  = workingImage.getPixel(x + 1, y);
  
      // Inline Grayscale Calculation using fast integer approximation:
      // (R * 77 + G * 150 + B * 29) >> 8 is a lightning-fast CPU shortcut for standard luminance
      // Force the sum to be treated as an integer so '>>' works perfectly
      final int center = (((pCenter.r as int) * 77) + ((pCenter.g as int) * 150) + ((pCenter.b as int) * 29)) >> 8;
      final int top    = (((pTop.r as int)    * 77) + ((pTop.g as int)    * 150) + ((pTop.b as int)    * 29)) >> 8;
      final int bottom = (((pBottom.r as int) * 77) + ((pBottom.g as int) * 150) + ((pBottom.b as int) * 29)) >> 8;
      final int left   = (((pLeft.r as int)   * 77) + ((pLeft.g as int)   * 150) + ((pLeft.b as int)   * 29)) >> 8;
      final int right  = (((pRight.r as int)  * 77) + ((pRight.g as int)  * 150) + ((pRight.b as int)  * 29)) >> 8;

  
      // Apply sharpening kernel math instantly
      int val = (center * 5) - top - bottom - left - right;
      
      // Clamp the values safely
      if (val < 0) val = 0;
      if (val > 255) val = 255;
  
      sharpGrayImage.setPixelRgb(x, y, val, val, val);
    }
  }

  workingImage = sharpGrayImage;

  // STEP C: Perspective Warp
  workingImage = _applyPerspectiveWarp(workingImage, input.customCorners);
  
  // STEP D: Cylindrical Flattening
  workingImage = _applyCylindricalFlattening(workingImage);

  if (input.isAndroidPlatform) {
    //Android: in-memory storage of the image pixels
    final metaData = InputImageMetadata(
      size: Size(workingImage.width.toDouble(), workingImage.height.toDouble()),
      rotation: InputImageRotation.rotation0deg,
      format: InputImageFormat.nv21,
      bytesPerRow: workingImage.width,
    );

   final Uint8List  processedBytes = _convertToNV21InMemory(workingImage);
    return InputImage.fromBytes(
      bytes: processedBytes,
      metadata: metaData, // Use your exact working code line here
    );
  } else { //iOS: need to store the image on disk
    try {
      // Use the image package's built-in encoder to convert your matrix to a real JPEG buffer.
      // This bypasses all native iOS row stride and channel limitations completely.
      final Uint8List pureDartJpegBytes = img.encodeJpg(workingImage, quality: 90);

      final directory = await getTemporaryDirectory();
      final filePath = '${directory.path}/ios_ocr_processing_cache.jpg';
      final file = File(filePath);
  
      // Write the clean, fully-stamped JPEG file out to disk
      await file.writeAsBytes(pureDartJpegBytes, flush: true);
  
      return InputImage.fromFilePath(file.path);
    } catch (iosEncodeError) {
      print("Pure Dart JPEG encoding failed on iOS: $iosEncodeError");
      return null;
    }
  }
}

/// Andorid only: Converts a grayscale img.Image to NV21 bytes directly in memory 
Uint8List _convertToNV21InMemory(img.Image image) {
  final int w = image.width;
  final int h = image.height;
  final int ySize = w * h;
  final int uvSize = (w * h) ~/ 2;
  
  final Uint8List nv21 = Uint8List(ySize + uvSize);

  int yIndex = 0;
  for (final pixel in image) {
    nv21[yIndex++] = pixel.r.toInt();
  }

  // Neutral color values for grayscale chroma channel
  nv21.fillRange(ySize, ySize + uvSize, 128);

  return nv21;
}

/// Corrects vertical perspective skews
img.Image _applyPerspectiveWarp(img.Image inputImage, List<math.Point<double>>? corners) {
  final int targetW = inputImage.width;
  final int targetH = inputImage.height;
  
  // 1. Create a blank destination image matching your single-channel layout
  img.Image outputImage;

  // 2. Extract direct flat byte references to eliminate wrapper overhead
  final Uint8List srcBytes = inputImage.toUint8List();
  final Uint8List dstBytes = Uint8List(targetW * targetH);

  final srcTopLeft = (corners != null && corners.isNotEmpty) ? corners[0] : const math.Point(0.0, 0.0);
  final srcTopRight = (corners != null && corners.length > 1) ? corners[1] : math.Point(targetW.toDouble(), 0.0);
  final srcBottomRight = (corners != null && corners.length > 2) ? corners[2] : math.Point(targetW.toDouble(), targetH.toDouble());
  final srcBottomLeft = (corners != null && corners.length > 3) ? corners[3] : math.Point(0.0, targetH.toDouble());

  final double invTargetW = 1.0 / targetW;

  for (int y = 0; y < targetH; y++) {
    final double v = y / targetH;
    final double oneMinusV = 1.0 - v;

    final double leftX  = oneMinusV * srcTopLeft.x + v * srcBottomLeft.x;
    final double rightX = oneMinusV * srcTopRight.x + v * srcBottomRight.x;
    final double leftY  = oneMinusV * srcTopLeft.y + v * srcBottomLeft.y;
    final double rightY = oneMinusV * srcTopRight.y + v * srcBottomRight.y;

    final double deltaX = (rightX - leftX) * invTargetW;
    final double deltaY = (rightY - leftY) * invTargetW;

    double currentSrcX = leftX;
    double doubleSrcY = leftY;
    
    // Cache the exact output row offset to speed up index calculations
    final int destRowOffset = y * targetW;

    for (int x = 0; x < targetW; x++) {
      final int intX = currentSrcX.toInt();
      final int intY = doubleSrcY.toInt();

      if (intX >= 0 && intX < targetW && intY >= 0 && intY < targetH) {
        // Direct pointer-based memory lookup (No getPixel wrapper)
        final int srcIndex = (intY * targetW) + intX;
        
        // Write byte directly to the exact destination array index
        dstBytes[destRowOffset + x] = srcBytes[srcIndex];
      }
      // If out of bounds, dstBytes defaults to 0 (neutral black background)

      currentSrcX += deltaX;
      doubleSrcY += deltaY;
    }
  }

  // 3. Re-inject the optimized flat array back into the output object wrapper
  outputImage = img.Image.fromBytes(
    width: targetW,
    height: targetH,
    bytes: dstBytes.buffer,
    numChannels: 1, // Single channel for grayscale/sharpened layout
    format: img.Format.uint8,
  );
  return outputImage;
}

/// Unrolls cylindrical packaging distortion horizontally
img.Image _applyCylindricalFlattening(img.Image inputImage) {

final int width = inputImage.width;
final int height = inputImage.height;
final flattenedImage = img.Image.from(inputImage);

// 1. Precompute the Horizontal Sin Map (The Lookup Table)
// This runs only 'width' times instead of 'width * height' times!
final List<int> xLookupTable = List<int>.filled(width, 0);
final double halfWidth = width / 2.0;

// Adjust this radius value to match your current algorithm's cylinder scale
final double cylinderRadius = width * 1.5; 

for (int x = 0; x < width; x++) {
  // Translate coordinate relative to center axis
  double dx = x - halfWidth;
  
  // Calculate the cylindrical warp factor once per column
  double theta = dx / cylinderRadius;
  double warpedX = halfWidth + (cylinderRadius * math.sin(theta));
  
  // Clamp and store the source coordinate as an integer lookup
  xLookupTable[x] = warpedX.round().clamp(0, width - 1);
}

// 2. Run the Main Processing Loop (Zero Trigonometry Inside!)
for (int y = 0; y < height; y++) {
  for (int x = 0; x < width; x++) {
    // Instant array lookup replacing the heavy math loop
    final int sourceX = xLookupTable[x];
    
    // Direct, fast pixel assignments
    final img.Color sourcePixel = inputImage.getPixel(sourceX, y);
    flattenedImage.setPixel(x, y, sourcePixel);
  }
}

return flattenedImage;
}
