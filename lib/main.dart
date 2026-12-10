import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

void main() {
  runApp(const ChromaAtelierApp());
}

class ChromaAtelierApp extends StatelessWidget {
  const ChromaAtelierApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Chroma Atelier',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF111114),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFE2A86B),
          secondary: Color(0xFFE2A86B),
          surface: Color(0xFF1B1B20),
        ),
      ),
      home: const AtelierStudioPage(),
    );
  }
}

class StrokePath {
  final List<Offset> normalizedPoints;
  final Color color;
  final double strokeWidth;

  StrokePath({
    required this.normalizedPoints,
    required this.color,
    required this.strokeWidth,
  });
}

class ProcessedImageResult {
  final Uint8List outlinePng;
  final List<int> paletteArgb;
  final double aspectRatio;

  ProcessedImageResult({
    required this.outlinePng,
    required this.paletteArgb,
    required this.aspectRatio,
  });
}

ProcessedImageResult _processImageIsolate(Uint8List rawBytes) {
  final decoded = img.decodeImage(rawBytes);
  if (decoded == null) {
    throw Exception('Could not decode image');
  }

  const int maxDim = 760;
  final img.Image resized = decoded.width >= decoded.height
      ? img.copyResize(decoded, width: maxDim)
      : img.copyResize(decoded, height: maxDim);

  final int w = resized.width;
  final int h = resized.height;

  final List<Float32List> lum = List.generate(h, (_) => Float32List(w));
  final Map<int, List<int>> colorBuckets = {};

  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final p = resized.getPixel(x, y);
      final int r = p.r.toInt();
      final int g = p.g.toInt();
      final int b = p.b.toInt();
      lum[y][x] = 0.299 * r + 0.587 * g + 0.114 * b;

      if (x % 2 == 0 && y % 2 == 0) {
        final bool isNearWhite = r > 242 && g > 242 && b > 242;
        final bool isNearBlack = r < 18 && g < 18 && b < 18;
        if (!isNearWhite && !isNearBlack) {
          final int key = ((r ~/ 24) << 16) | ((g ~/ 24) << 8) | (b ~/ 24);
          final entry = colorBuckets.putIfAbsent(key, () => [0, 0, 0, 0]);
          entry[0] += r;
          entry[1] += g;
          entry[2] += b;
          entry[3] += 1;
        }
      }
    }
  }

  final out = img.Image(width: w, height: h, numChannels: 4);
  for (int y = 1; y < h - 1; y++) {
    for (int x = 1; x < w - 1; x++) {
      final double gx = -lum[y - 1][x - 1] +
          lum[y - 1][x + 1] -
          2 * lum[y][x - 1] +
          2 * lum[y][x + 1] -
          lum[y + 1][x - 1] +
          lum[y + 1][x + 1];

      final double gy = -lum[y - 1][x - 1] -
          2 * lum[y - 1][x] -
          lum[y - 1][x + 1] +
          lum[y + 1][x - 1] +
          2 * lum[y + 1][x] +
          lum[y + 1][x + 1];

      final double mag = sqrt(gx * gx + gy * gy);
      if (mag > 36) {
        final int alpha = (mag * 2.1).clamp(40, 255).toInt();
        out.setPixelRgba(x, y, 22, 22, 26, alpha);
      } else {
        out.setPixelRgba(x, y, 0, 0, 0, 0);
      }
    }
  }

  final sortedBuckets = colorBuckets.values.toList()
    ..sort((a, b) => b[3].compareTo(a[3]));

  final List<List<int>> chosenRgb = [];
  for (final bucket in sortedBuckets) {
    final int count = bucket[3];
    final int avgR = bucket[0] ~/ count;
    final int avgG = bucket[1] ~/ count;
    final int avgB = bucket[2] ~/ count;

    bool tooClose = false;
    for (final c in chosenRgb) {
      final double dist = sqrt(
        pow(avgR - c[0], 2) + pow(avgG - c[1], 2) + pow(avgB - c[2], 2),
      );
      if (dist < 42) {
        tooClose = true;
        break;
      }
    }
    if (!tooClose) {
      chosenRgb.add([avgR, avgG, avgB]);
      if (chosenRgb.length >= 10) break;
    }
  }

  if (chosenRgb.isEmpty) {
    chosenRgb.addAll([
      [217, 107, 67],
      [74, 134, 168],
      [112, 163, 117],
      [224, 184, 83],
      [148, 107, 168],
    ]);
  }

  final List<int> paletteArgb = chosenRgb
      .map((c) => (0xFF << 24) | (c[0] << 16) | (c[1] << 8) | c[2])
      .toList();

  return ProcessedImageResult(
    outlinePng: Uint8List.fromList(img.encodePng(out)),
    paletteArgb: paletteArgb,
    aspectRatio: w / h,
  );
}

class AtelierStudioPage extends StatefulWidget {
  const AtelierStudioPage({super.key});

  @override
  State<AtelierStudioPage> createState() => _AtelierStudioPageState();
}

class _AtelierStudioPageState extends State<AtelierStudioPage> {
  final ImagePicker _picker = ImagePicker();

  Uint8List? _originalBytes;
  Uint8List? _outlineBytes;
  double _aspectRatio = 4 / 3;
  List<Color> _palette = const [
    Color(0xFFD96B43),
    Color(0xFF4A86A8),
    Color(0xFF70A375),
    Color(0xFFE0B853),
    Color(0xFF946BA8),
  ];

  final List<StrokePath> _strokes = [];
  StrokePath? _currentStroke;

  Color _selectedColor = const Color(0xFFD96B43);
  double _brushSize = 14.0;
  bool _isEraser = false;
  bool _stylusOnly = false;
  bool _showReference = false;
  bool _isProcessing = false;

  Future<void> _pickAndProcessImage() async {
    final XFile? file = await _picker.pickImage(source: ImageSource.gallery);
    if (file == null) return;

    setState(() => _isProcessing = true);
    try {
      final bytes = await file.readAsBytes();
      final result = await compute(_processImageIsolate, bytes);
      final colors = result.paletteArgb.map((argb) => Color(argb)).toList();

      setState(() {
        _originalBytes = bytes;
        _outlineBytes = result.outlinePng;
        _aspectRatio = result.aspectRatio;
        _palette = colors;
        _selectedColor = colors.first;
        _isEraser = false;
        _strokes.clear();
        _currentStroke = null;
      });
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  String _hexLabel(Color c) {
    final hex = c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2);
    return '#${hex.toUpperCase()}';
  }

  void _onPointerDown(PointerDownEvent event, Size boxSize) {
    if (_stylusOnly && event.kind != PointerDeviceKind.stylus) return;
    final norm = Offset(
      (event.localPosition.dx / boxSize.width).clamp(0.0, 1.0),
      (event.localPosition.dy / boxSize.height).clamp(0.0, 1.0),
    );
    setState(() {
      _currentStroke = StrokePath(
        normalizedPoints: [norm],
        color: _isEraser ? Colors.white : _selectedColor,
        strokeWidth: _brushSize,
      );
      _strokes.add(_currentStroke!);
    });
  }

  void _onPointerMove(PointerMoveEvent event, Size boxSize) {
    if (_currentStroke == null) return;
    if (_stylusOnly && event.kind != PointerDeviceKind.stylus) return;
    final norm = Offset(
      (event.localPosition.dx / boxSize.width).clamp(0.0, 1.0),
      (event.localPosition.dy / boxSize.height).clamp(0.0, 1.0),
    );
    setState(() {
      _currentStroke!.normalizedPoints.add(norm);
    });
  }

  void _onPointerUp(PointerUpEvent event) {
    _currentStroke = null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: _isProcessing
                      ? const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 16),
                            Text('Extracting line art & pigment palette...'),
                          ],
                        )
                      : _buildCanvasStage(),
                ),
              ),
            ),
            _buildBottomDock(),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF18181D),
        border: Border(bottom: BorderSide(color: Color(0xFF282830))),
      ),
      child: Row(
        children: [
          const Text(
            'CHROMA ATELIER',
            style: TextStyle(
              letterSpacing: 2.2,
              fontWeight: FontWeight.w600,
              fontSize: 15,
              color: Color(0xFFE2A86B),
            ),
          ),
          const Spacer(),
          FilterChip(
            label: const Text('Stylus Only'),
            selected: _stylusOnly,
            onSelected: (v) => setState(() => _stylusOnly = v),
          ),
          const SizedBox(width: 8),
          if (_originalBytes != null)
            IconButton(
              tooltip: 'Toggle Reference Image',
              icon: Icon(
                _showReference ? Icons.visibility : Icons.visibility_outlined,
                color: _showReference ? const Color(0xFFE2A86B) : Colors.white70,
              ),
              onPressed: () => setState(() => _showReference = !_showReference),
            ),
          IconButton(
            tooltip: 'Undo Stroke',
            icon: const Icon(Icons.undo),
            onPressed: _strokes.isEmpty
                ? null
                : () => setState(() => _strokes.removeLast()),
          ),
          IconButton(
            tooltip: 'Clear Canvas',
            icon: const Icon(Icons.delete_outline),
            onPressed: _strokes.isEmpty
                ? null
                : () => setState(() => _strokes.clear()),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _pickAndProcessImage,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('Import Image'),
          ),
        ],
      ),
    );
  }

  Widget _buildCanvasStage() {
    return AspectRatio(
      aspectRatio: _aspectRatio,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black54,
                  blurRadius: 24,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Listener(
                    onPointerDown: (e) => _onPointerDown(e, size),
                    onPointerMove: (e) => _onPointerMove(e, size),
                    onPointerUp: _onPointerUp,
                    child: CustomPaint(
                      painter: _CanvasPainter(strokes: List.of(_strokes)),
                    ),
                  ),
                  if (_outlineBytes != null && !_showReference)
                    IgnorePointer(
                      child: Image.memory(
                        _outlineBytes!,
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                      ),
                    ),
                  if (_originalBytes != null && _showReference)
                    IgnorePointer(
                      child: Image.memory(
                        _originalBytes!,
                        fit: BoxFit.fill,
                      ),
                    ),
                  if (_outlineBytes == null && _strokes.isEmpty)
                    IgnorePointer(
                      child: Center(
                        child: Text(
                          'Import an image to extract outlines & colours,\nor start sketching directly with your pencil.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.black.withValues(alpha: 0.45),
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBottomDock() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        color: Color(0xFF18181D),
        border: Border(top: BorderSide(color: Color(0xFF282830))),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _palette.map((color) {
                  final bool selected = !_isEraser && _selectedColor == color;
                  return Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _isEraser = false;
                        _selectedColor = color;
                      }),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: selected ? 42 : 36,
                            height: selected ? 42 : 36,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected ? Colors.white : Colors.white24,
                                width: selected ? 3 : 1.5,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _hexLabel(color),
                            style: TextStyle(
                              fontSize: 10,
                              color: selected ? Colors.white : Colors.white54,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(width: 12),
          IconButton.filledTonal(
            tooltip: 'Eraser',
            isSelected: _isEraser,
            icon: const Icon(Icons.auto_fix_normal),
            onPressed: () => setState(() => _isEraser = !_isEraser),
          ),
          const SizedBox(width: 12),
          const Icon(Icons.brush, size: 18, color: Colors.white70),
          SizedBox(
            width: 130,
            child: Slider(
              min: 2,
              max: 48,
              value: _brushSize,
              onChanged: (v) => setState(() => _brushSize = v),
            ),
          ),
        ],
      ),
    );
  }
}

class _CanvasPainter extends CustomPainter {
  final List<StrokePath> strokes;

  _CanvasPainter({required this.strokes});

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      if (stroke.normalizedPoints.isEmpty) continue;
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.normalizedPoints.length == 1) {
        final p = stroke.normalizedPoints.first;
        canvas.drawCircle(
          Offset(p.dx * size.width, p.dy * size.height),
          stroke.strokeWidth / 2,
          paint..style = PaintingStyle.fill,
        );
      } else {
        final path = Path();
        final first = stroke.normalizedPoints.first;
        path.moveTo(first.dx * size.width, first.dy * size.height);
        for (int i = 1; i < stroke.normalizedPoints.length; i++) {
          final p = stroke.normalizedPoints[i];
          path.lineTo(p.dx * size.width, p.dy * size.height);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CanvasPainter oldDelegate) => true;
}
