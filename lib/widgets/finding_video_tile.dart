import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

class FindingVideoTile extends StatelessWidget {
  const FindingVideoTile({
    super.key,
    required this.attachment,
    required this.size,
  });

  final Map<String, dynamic> attachment;
  final double size;

  static bool isVideo(Map<String, dynamic> attachment) =>
      attachment['mime_type']?.toString().startsWith('video/') == true;

  @override
  Widget build(BuildContext context) {
    final path = attachment['local_file_path']?.toString() ?? '';
    final title = attachment['filename']?.toString() ?? 'Finding video';
    return SizedBox.square(
      dimension: size,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          icon: const Icon(Icons.play_circle_outline),
          tooltip: 'Play $title',
          onPressed: path.isEmpty
              ? null
              : () => showDialog<void>(
                  context: context,
                  builder: (context) =>
                      _FindingVideoDialog(title: title, file: File(path)),
                ),
        ),
      ),
    );
  }
}

class _FindingVideoDialog extends StatefulWidget {
  const _FindingVideoDialog({required this.title, required this.file});

  final String title;
  final File file;

  @override
  State<_FindingVideoDialog> createState() => _FindingVideoDialogState();
}

class _FindingVideoDialogState extends State<_FindingVideoDialog> {
  late final VideoPlayerController _player;
  late final Future<void> _ready;

  @override
  void initState() {
    super.initState();
    _player = VideoPlayerController.file(widget.file);
    _ready = _player.initialize();
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    content: SizedBox(
      width: 480,
      child: FutureBuilder<void>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Text('This video could not be played on this device.');
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              heightFactor: 2,
              child: CircularProgressIndicator(),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                ),
                child: AspectRatio(
                  aspectRatio: _player.value.aspectRatio,
                  child: VideoPlayer(_player),
                ),
              ),
              VideoProgressIndicator(_player, allowScrubbing: true),
              ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: _player,
                builder: (context, value, child) => IconButton(
                  tooltip: value.isPlaying ? 'Pause video' : 'Play video',
                  icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
                  onPressed: value.isPlaying ? _player.pause : _player.play,
                ),
              ),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );
}
