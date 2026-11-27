import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:giphy_picker/giphy_picker.dart';

import 'device_settings.dart';
import 'gif_buddy_client.dart';
import 'settings_screen.dart';

// Create a Giphy API key at https://developers.giphy.com/dashboard/
// And insert it in the line below:
// Giphy API key, injected at build time so it never lives in the repo:
//   flutter run --dart-define-from-file=giphy.env.json
// giphy.env.json is git-ignored and contains {"GIPHY_API_KEY": "..."}.
const _giphyApiKey = String.fromEnvironment('GIPHY_API_KEY');
const _maxBytes = 4 * 1024 * 1024;

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(home: MyHomePage(title: 'Gif Buddy'));
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key, required this.title});
  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  GiphyGif? _gif;
  String _host = DeviceSettings.defaultHost;
  bool? _deviceOnline;
  final _textController = TextEditingController();
  bool _sendingText = false;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _sendText() async {
    setState(() => _sendingText = true);
    try {
      await GifBuddyClient(_host).sendText(_textController.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _textController.text.isEmpty
                ? 'LED text cleared.'
                : 'Text sent to badge.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) _showError(e.toString());
    } finally {
      if (mounted) setState(() => _sendingText = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _loadHostAndPing();
  }

  Future<void> _loadHostAndPing() async {
    final host = await DeviceSettings.getHost();
    if (!mounted) return;
    setState(() => _host = host);
    await _refreshLiveness();
  }

  Future<bool> _refreshLiveness() async {
    debugPrint('[gif-buddy] pinging host=$_host');
    final online = await GifBuddyClient(_host).ping();
    debugPrint('[gif-buddy] ping result: $online');
    if (mounted) setState(() => _deviceOnline = online);
    return online;
  }

  Future<void> _openSettings() async {
    final newHost = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const SettingsScreen()));
    if (newHost != null && newHost != _host) {
      setState(() {
        _host = newHost;
        _deviceOnline = null;
      });
      await _refreshLiveness();
    }
  }

  String? _pickUrl(GiphyGif gif) {
    // The badge decoder accepts GIFs up to 480 pixels wide.
    // Giphy's animated fixed-width rendition is 200px and fits comfortably.
    final small = gif.images.fixedWidth;
    if (small?.url != null) return small!.url;
    final original = gif.images.original;
    final downsized = gif.images.downsized;
    final originalSize = int.tryParse(original?.size ?? '');
    if (original?.url != null &&
        (originalSize == null || originalSize <= _maxBytes)) {
      return original!.url;
    }
    if (downsized?.url != null) {
      return downsized!.url;
    }
    return original?.url;
  }

  /// Pick a GIF (or a sticker, when [sticker] is true) from Giphy and send it
  /// to the device. Stickers come from Giphy's sticker search/trending and are
  /// GIFs with transparent backgrounds.
  Future<void> _pickAndSend({bool sticker = false}) async {
    if (_giphyApiKey.isEmpty) {
      _showError(
        'No Giphy API key in this build. Build with '
        '--dart-define-from-file=giphy.env.json',
      );
      return;
    }
    await _refreshLiveness();
    if (!mounted) return;

    debugPrint('[gif-buddy] opening Giphy picker (sticker=$sticker)…');
    final gif = await GiphyPicker.pickGif(
      context: context,
      apiKey: _giphyApiKey,
      sticker: sticker,
      searchHintText: sticker ? 'Search GIPHY stickers' : 'Search GIPHY',
      appBarBuilder: (context, {title, actions}) => AppBar(
        title: title,
        actions: actions,
        backgroundColor: Colors.red.shade500,
      ),
    );
    if (gif == null) {
      debugPrint('[gif-buddy] picker returned null (cancelled)');
      return;
    }
    if (!mounted) {
      debugPrint('[gif-buddy] picker returned but widget unmounted');
      return;
    }
    debugPrint(
      '[gif-buddy] picked gif title="${gif.title}" '
      'original=${gif.images.original?.url} size=${gif.images.original?.size} '
      'downsized=${gif.images.downsized?.url} size=${gif.images.downsized?.size}',
    );
    setState(() => _gif = gif);

    final url = _pickUrl(gif);
    debugPrint('[gif-buddy] chose url=$url');
    if (url == null) {
      _showError('No downloadable URL on this GIF.');
      return;
    }

    final client = GifBuddyClient(_host);
    final progress = ValueNotifier<double?>(null);
    _showProgressDialog(progress);
    // Start the device's loading animation now (not awaited), so it doesn't
    // sit frozen on the old GIF while we download this one from Giphy.
    unawaited(client.showLoading());

    try {
      debugPrint('[gif-buddy] downloading from giphy…');
      final bytes = await client.downloadGif(url);
      debugPrint('[gif-buddy] downloaded ${bytes.length} bytes');
      if (bytes.length > _maxBytes) {
        debugPrint('[gif-buddy] over max ($_maxBytes), trying downsized…');
        final downsizedUrl =
            gif.images.fixedWidthSmall?.url ?? gif.images.downsized?.url;
        if (downsizedUrl != null && downsizedUrl != url) {
          final fallback = await client.downloadGif(downsizedUrl);
          debugPrint('[gif-buddy] downsized download ${fallback.length} bytes');
          if (fallback.length > _maxBytes) {
            throw PayloadTooLargeException(
              'GIF is ${fallback.length} bytes after downsize; device max is $_maxBytes.',
            );
          }
          debugPrint(
            '[gif-buddy] uploading ${fallback.length} bytes to $_host',
          );
          await client.uploadGif(
            fallback,
            onProgress: (s, t) => progress.value = t > 0 ? s / t : null,
          );
          debugPrint('[gif-buddy] upload OK (${fallback.length} bytes)');
          _dismissDialog();
          _showSuccess(fallback.length);
          return;
        }
        throw PayloadTooLargeException(
          'GIF is ${bytes.length} bytes; device max is $_maxBytes and no downsized variant available.',
        );
      }
      debugPrint('[gif-buddy] uploading ${bytes.length} bytes to $_host');
      await client.uploadGif(
        bytes,
        onProgress: (s, t) => progress.value = t > 0 ? s / t : null,
      );
      debugPrint('[gif-buddy] upload OK (${bytes.length} bytes)');
      _dismissDialog();
      _showSuccess(bytes.length);
    } on PayloadTooLargeException catch (e) {
      debugPrint('[gif-buddy] PayloadTooLarge: ${e.message}');
      _dismissDialog();
      _showError(e.message);
    } on DeviceUnreachableException catch (e) {
      debugPrint('[gif-buddy] DeviceUnreachable: ${e.message}');
      _dismissDialog();
      _showError(e.message);
    } catch (e, st) {
      debugPrint('[gif-buddy] unexpected error: $e\n$st');
      _dismissDialog();
      _showError('Upload failed: $e');
    }
  }

  Future<void> _sendTestGif() async {
    debugPrint(
      '[gif-buddy:test] === BEGIN test send (assets/gengar.gif → $_host) ===',
    );
    await _refreshLiveness();
    if (!mounted) return;

    final Uint8List bytes;
    try {
      final data = await rootBundle.load('assets/gengar.gif');
      bytes = data.buffer.asUint8List();
    } catch (e) {
      debugPrint('[gif-buddy:test] failed to load asset: $e');
      _showError('Could not load assets/gengar.gif: $e');
      return;
    }
    debugPrint(
      '[gif-buddy:test] loaded ${bytes.length} bytes, '
      'first8=${bytes.take(8).toList()} (GIF magic should be [71, 73, 70, 56, ...])',
    );

    final client = GifBuddyClient(_host);
    final progress = ValueNotifier<double?>(null);
    _showProgressDialog(progress);

    try {
      await client.uploadGif(
        bytes,
        onProgress: (s, t) => progress.value = t > 0 ? s / t : null,
      );
      debugPrint('[gif-buddy:test] upload OK (${bytes.length} bytes)');
      _dismissDialog();
      _showSuccess(bytes.length);
    } on PayloadTooLargeException catch (e) {
      debugPrint('[gif-buddy:test] PayloadTooLarge: ${e.message}');
      _dismissDialog();
      _showError(e.message);
    } on DeviceUnreachableException catch (e) {
      debugPrint('[gif-buddy:test] DeviceUnreachable: ${e.message}');
      _dismissDialog();
      _showError(e.message);
    } catch (e, st) {
      debugPrint('[gif-buddy:test] unexpected error: $e\n$st');
      _dismissDialog();
      _showError('Upload failed: $e');
    } finally {
      debugPrint('[gif-buddy:test] === END test send ===');
    }
  }

  void _showProgressDialog(ValueListenable<double?> progress) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Sending to gif-buddy'),
        content: ValueListenableBuilder<double?>(
          valueListenable: progress as ValueNotifier<double?>,
          builder: (_, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: value),
              const SizedBox(height: 12),
              Text(
                value == null
                    ? 'Uploading…'
                    : '${(value * 100).toStringAsFixed(0)}%',
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _dismissDialog() {
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  void _showSuccess(int bytes) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Sent ${(bytes / 1024).toStringAsFixed(1)} KB to gif-buddy.',
        ),
      ),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red.shade700),
    );
  }

  @override
  Widget build(BuildContext context) {
    final offline = _deviceOnline == false;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _gif?.title?.isNotEmpty == true ? _gif!.title! : widget.title,
        ),
        backgroundColor: Colors.red.shade500,
        actions: [
          IconButton(
            tooltip: 'Send bundled gengar.gif (debug)',
            icon: const Icon(Icons.bug_report),
            onPressed: _sendTestGif,
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Column(
        children: [
          if (offline)
            MaterialBanner(
              backgroundColor: Colors.amber.shade100,
              content: Text(
                'Device "$_host" appears offline. You can still pick a GIF.',
              ),
              leading: const Icon(Icons.wifi_off),
              actions: [
                TextButton(
                  onPressed: _refreshLiveness,
                  child: const Text('Retry'),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _textController,
                  maxLength: 160,
                  maxLines: 1,
                  decoration: const InputDecoration(
                    labelText: 'Scrolling badge text',
                    hintText: 'HELLO FROM GIF BUDDY',
                    helperText:
                        'Letters, numbers and symbols. Empty text clears the LEDs.',
                    border: OutlineInputBorder(),
                  ),
                ),
                FilledButton.icon(
                  onPressed: _sendingText ? null : _sendText,
                  icon: const Icon(Icons.send),
                  label: Text(_sendingText ? 'Sending…' : 'Send text'),
                ),
              ],
            ),
          ),
          Expanded(
            child: SafeArea(
              child: Center(
                child: _gif == null
                    ? const Text('Pick a gif..')
                    : GiphyImage.original(gif: _gif!),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Stickers: Giphy's transparent-background animations
          FloatingActionButton.small(
            heroTag: 'stickers',
            tooltip: 'Search stickers',
            backgroundColor: Colors.red.shade300,
            onPressed: () => _pickAndSend(sticker: true),
            child: const Icon(Icons.emoji_emotions),
          ),
          const SizedBox(height: 12),
          FloatingActionButton(
            heroTag: 'gifs',
            tooltip: 'Search GIFs',
            backgroundColor: Colors.red.shade500,
            onPressed: _pickAndSend,
            child: const Icon(Icons.search),
          ),
        ],
      ),
    );
  }
}
