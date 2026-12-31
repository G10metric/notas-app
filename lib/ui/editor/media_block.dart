import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_your_image/crop_your_image.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../core/crdt.dart';
import '../../core/tree.dart';
import '../../services.dart';
import '../theme.dart';
import 'note_editor.dart';

/// Abre um editor de corte para a imagem do bloco e salva o resultado (item 21).
Future<void> cropMedia(BuildContext context, NoteEditorState editor, Entity block) async {
  final id = block.str('media');
  if (id == null) return;
  final bytes = await AppServices.instance.mediaBytes(id);
  if (bytes == null || !context.mounted) return;
  final controller = CropController();
  final cropped = await showDialog<Uint8List>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        AppBar(
          title: const Text('Cropar imagem'),
          automaticallyImplyLeading: false,
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
            TextButton(onPressed: controller.crop, child: const Text('Aplicar')),
          ],
        ),
        SizedBox(
          width: 600,
          height: 420,
          child: Crop(
            image: bytes,
            controller: controller,
            onCropped: (result) {
              if (result is CropSuccess) {
                Navigator.pop(ctx, result.croppedImage);
              } else {
                Navigator.pop(ctx);
              }
            },
          ),
        ),
      ]),
    ),
  );
  if (cropped == null) return;
  final services = AppServices.instance;
  final newId = await services.media.importBytes(cropped, 'image/png');
  var aspect = (block['aspect'] as num?)?.toDouble() ?? 1.0;
  try {
    final codec = await ui.instantiateImageCodec(cropped);
    final frame = await codec.getNextFrame();
    aspect = frame.image.width / frame.image.height;
    frame.image.dispose();
  } catch (_) {}
  editor.repo.batch((s) {
    s(block.id, 'media', newId);
    s(block.id, 'aspect', aspect);
  });
}

/// Imagem, GIF animado ou vídeo, redimensionável pelos cantos mantendo a proporção.
class MediaBlock extends StatefulWidget {
  final NoteEditorState editor;
  final Entity block;
  const MediaBlock({super.key, required this.editor, required this.block});

  @override
  State<MediaBlock> createState() => _MediaBlockState();
}

class _MediaBlockState extends State<MediaBlock> {
  double? _dragWidth;
  Future<Uint8List?>? _bytes;
  VideoPlayerController? _video;
  String? _loadedId;

  String? get mediaId => widget.block.str('media');
  bool get isVideo => widget.block['type'] == BlockType.video;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void didUpdateWidget(MediaBlock old) {
    super.didUpdateWidget(old);
    if (mediaId != _loadedId || (_bytes == null && _video == null)) _init();
  }

  void _init() {
    final id = mediaId;
    _loadedId = id;
    if (id == null || !AppServices.instance.media.has(id)) {
      _bytes = null;
      _video?.dispose();
      _video = null;
      return;
    }
    if (isVideo) {
      _video?.dispose();
      final v = VideoPlayerController.networkUrl(AppServices.instance.mediaServer.url(id));
      _video = v;
      v.initialize().then((_) {
        if (!mounted) return;
        final ar = v.value.aspectRatio;
        final saved = (widget.block['aspect'] as num?)?.toDouble();
        if (ar > 0 && (saved == null || (saved - ar).abs() > 0.01)) {
          widget.editor.repo.set(widget.block.id, 'aspect', ar);
        }
        setState(() {});
      });
      v.addListener(() {
        if (mounted) setState(() {});
      });
    } else {
      _bytes = AppServices.instance.mediaBytes(id);
    }
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  Widget _resizeHandle(Alignment align, double maxWidth, double width) {
    return Positioned(
      left: align.x < 0 ? -6 : null,
      right: align.x > 0 ? -6 : null,
      bottom: -6,
      child: MouseRegion(
        cursor: align.x < 0 ? SystemMouseCursors.resizeDownLeft : SystemMouseCursors.resizeDownRight,
        child: GestureDetector(
          onPanUpdate: (d) => setState(() {
            final dx = align.x < 0 ? -d.delta.dx : d.delta.dx;
            _dragWidth = ((_dragWidth ?? width) + dx).clamp(80.0, maxWidth);
          }),
          onPanEnd: (_) {
            if (_dragWidth != null) widget.editor.repo.set(widget.block.id, 'width', _dragWidth);
            _dragWidth = null;
          },
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: context.notesColors.accent,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final aspect = ((widget.block['aspect'] as num?)?.toDouble() ?? 16 / 9).clamp(0.1, 10.0);
    return LayoutBuilder(builder: (context, cons) {
      final maxW = cons.maxWidth.isFinite ? cons.maxWidth - 8 : 600.0;
      final width = (_dragWidth ?? (widget.block['width'] as num?)?.toDouble() ?? 360).clamp(80.0, maxW);
      final height = width / aspect;
      Widget content;
      if (mediaId == null || !AppServices.instance.media.has(mediaId!)) {
        content = Container(
          color: context.notesColors.text.withValues(alpha: 0.06),
          alignment: Alignment.center,
          child: const Text('Mídia ainda não sincronizada', textAlign: TextAlign.center),
        );
      } else if (isVideo) {
        final v = _video;
        content = v == null || !v.value.isInitialized
            ? const Center(child: CircularProgressIndicator())
            : Stack(children: [
                Positioned.fill(child: VideoPlayer(v)),
                Positioned.fill(
                  child: GestureDetector(
                    onTap: () => v.value.isPlaying ? v.pause() : v.play(),
                    child: AnimatedOpacity(
                      opacity: v.value.isPlaying ? 0 : 1,
                      duration: const Duration(milliseconds: 200),
                      child: Container(
                        color: Colors.black26,
                        alignment: Alignment.center,
                        child: const Icon(Icons.play_circle_fill, size: 56, color: Colors.white),
                      ),
                    ),
                  ),
                ),
                Positioned(left: 0, right: 0, bottom: 0, child: VideoProgressIndicator(v, allowScrubbing: true)),
              ]);
      } else {
        content = FutureBuilder<Uint8List?>(
          future: _bytes,
          builder: (ctx, snap) => snap.data == null
              ? const Center(child: CircularProgressIndicator())
              : Image.memory(snap.data!, fit: BoxFit.contain, gaplessPlayback: true),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Align(
          alignment: switch (widget.block['align']) {
            'center' => Alignment.center,
            'right' => Alignment.centerRight,
            _ => Alignment.centerLeft,
          },
          child: Focus(
            focusNode: widget.editor.focusFor(widget.block.id),
            child: GestureDetector(
              onTap: () {
                widget.editor.focusFor(widget.block.id).requestFocus();
                widget.editor.activeBlock = widget.block.id;
              },
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(width: width, height: height, child: content),
                  ),
                  _resizeHandle(Alignment.bottomLeft, maxW, width),
                  _resizeHandle(Alignment.bottomRight, maxW, width),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}
