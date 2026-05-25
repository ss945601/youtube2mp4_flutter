import 'dart:convert';
import 'dart:io';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:yt_downloader/yt_downloader.dart';

void main() {
  runApp(const Youtube2Mp4App());
}

class Youtube2Mp4App extends StatelessWidget {
  const Youtube2Mp4App({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = GoogleFonts.spaceGroteskTextTheme();

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFF6B35),
          brightness: Brightness.light,
        ),
        textTheme: textTheme,
        scaffoldBackgroundColor: const Color(0xFFF7F2E8),
      ),
      home: const DownloaderHomePage(),
    );
  }
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException();

  @override
  String toString() => '下載已取消';
}

class YouTubeDownloader implements Downloader {
  static const _defaultHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Accept': '*/*',
    'Accept-Language': 'en-US,en;q=0.9',
    'Accept-Encoding': 'identity',
    'Origin': 'https://www.youtube.com',
    'Referer': 'https://www.youtube.com/',
    'Connection': 'keep-alive',
    'Pragma': 'no-cache',
    'Cache-Control': 'no-cache',
  };

  bool _cancelRequested = false;

  void cancelActiveDownload() {
    _cancelRequested = true;
  }

  void resetCancellation() {
    _cancelRequested = false;
  }

  @override
  Future<void> download({
    required String url,
    required String outputPath,
    Map<String, String>? headers,
    void Function(double progress)? onProgress,
  }) async {
    if (_cancelRequested) {
      throw const DownloadCancelledException();
    }

    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers.addAll(_defaultHeaders);
      if (headers != null) {
        request.headers.addAll(headers);
      }
      request.headers['Range'] = 'bytes=0-';

      final response = await client.send(request);
      if (response.statusCode == 403) {
        await response.stream.drain();
        throw HttpException('HTTP 403 Forbidden', uri: Uri.parse(url));
      }

      if (response.statusCode != 200 && response.statusCode != 206) {
        await response.stream.drain();
        throw HttpException('HTTP ${response.statusCode}', uri: Uri.parse(url));
      }

      final contentLength = response.contentLength ?? 0;
      if (contentLength > 0 && contentLength < 10000) {
        await response.stream.drain();
        throw HttpException('Response too small ($contentLength bytes)', uri: Uri.parse(url));
      }

      final file = File(outputPath);
      final sink = file.openWrite();
      var downloaded = 0;

      await for (final chunk in response.stream) {
        if (_cancelRequested) {
          await sink.close();
          if (await file.exists()) {
            await file.delete();
          }
          throw const DownloadCancelledException();
        }

        sink.add(chunk);
        downloaded += chunk.length;
        if (onProgress != null && contentLength > 0) {
          onProgress(downloaded / contentLength);
        }
      }

      await sink.close();

      final fileSize = await file.length();
      if (fileSize < 10000) {
        await file.delete();
        throw HttpException('Downloaded file too small ($fileSize bytes)', uri: Uri.parse(url));
      }
    } finally {
      client.close();
    }
  }
}

class DownloaderHomePage extends StatefulWidget {
  const DownloaderHomePage({super.key});

  @override
  State<DownloaderHomePage> createState() => _DownloaderHomePageState();
}

class _DownloaderHomePageState extends State<DownloaderHomePage> {
  static const _surface = Color(0xFFFFFCF7);
  static const _ink = Color(0xFF201A17);
  static const _muted = Color(0xFF6E625B);
  static const _accent = Color(0xFFFF6B35);
  static const _accentAlt = Color(0xFF1947E5);

  final TextEditingController _urlController = TextEditingController();
  final YouTubeDownloader _downloader = YouTubeDownloader();
  late final YtDownloader _yt = YtDownloader(downloader: _downloader);

  VideoInfo? _info;
  DownloadFormat? _selectedFormat;
  ExportType _selectedExportType = ExportType.videoWithAudio;
  SaveMode _selectedSaveMode = SaveMode.defaultLocation;
  bool _isFetching = false;
  bool _isSearching = false;
  bool _isDownloading = false;
  double _progress = 0;
  String? _statusMessage;
  String? _searchError;
  String? _errorMessage;
  List<SearchResult> _searchResults = [];

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _loadPreview() async {
    final input = _urlController.text.trim();
    if (input.isEmpty) {
      setState(() {
        _errorMessage = '請先輸入影片網址或搜尋關鍵字。';
        _statusMessage = null;
        _searchResults = [];
      });
      return;
    }

    if (!_isYouTubeLink(input)) {
      await _searchYoutube(input);
      return;
    }

    setState(() {
      _isFetching = true;
      _errorMessage = null;
      _searchError = null;
      _statusMessage = '正在取得影片資訊與下載選項...';
      _info = null;
      _selectedFormat = null;
      _searchResults = [];
      _progress = 0;
    });

    try {
      final info = await _yt.getInfo(input);
      final hasVideoWithAudio = info.formats.videoWithAudio.isNotEmpty;
      final hasAudioOnly = info.formats.audioOnly.isNotEmpty;

      if (!hasVideoWithAudio && !hasAudioOnly) {
        throw Exception('找不到可下載的格式。');
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _info = info;
        _selectedExportType = hasVideoWithAudio
            ? ExportType.videoWithAudio
            : ExportType.audioOnly;
        _selectedFormat = _selectedExportType == ExportType.videoWithAudio
            ? info.formats.best
            : _getDefaultAudioExtractionFormat(info);
        _statusMessage = '預覽完成，請選擇格式與下載方式。';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _info = null;
        _selectedFormat = null;
        _errorMessage = error.toString().replaceFirst('Exception: ', '');
        _statusMessage = null;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isFetching = false;
        });
      }
    }
  }

  bool _isYouTubeLink(String input) {
    final uri = Uri.tryParse(input);
    if (uri == null) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host.contains('youtube.com') || host.contains('youtu.be')) {
      return true;
    }
    final path = uri.path.toLowerCase();
    return path.contains('/watch') || path.contains('/shorts');
  }

  Future<void> _searchYoutube(String query) async {
    setState(() {
      _isSearching = true;
      _searchError = null;
      _statusMessage = '正在搜尋 YouTube...';
      _searchResults = [];
      _info = null;
      _selectedFormat = null;
      _progress = 0;
      _errorMessage = null;
    });

    try {
      final uri = Uri.https('www.youtube.com', '/results', {'search_query': query});
      final response = await http.get(
        uri,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
          'Accept-Language': 'en-US,en;q=0.9',
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      );
      if (response.statusCode != 200) {
        throw Exception('搜尋失敗：HTTP ${response.statusCode}');
      }

      final results = _parseYoutubeSearchResults(response.body);
      if (results.isEmpty) {
        throw Exception('未找到搜尋結果。');
      }

      if (!mounted) return;
      setState(() {
        _searchResults = results;
        _statusMessage = '搜尋完成，點擊結果可直接載入預覽。';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _searchError = error.toString().replaceFirst('Exception: ', '');
        _statusMessage = null;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSearching = false;
        });
      }
    }
  }

  List<SearchResult> _parseYoutubeSearchResults(String body) {
    final marker = 'ytInitialData = ';
    final start = body.indexOf(marker);
    if (start < 0) {
      return [];
    }

    int index = start + marker.length;
    int depth = 0;
    bool inString = false;
    String stringQuote = '';
    bool escaping = false;
    final buffer = StringBuffer();

    while (index < body.length) {
      final char = body[index];
      buffer.write(char);
      if (inString) {
        if (escaping) {
          escaping = false;
        } else if (char == '\\') {
          escaping = true;
        } else if (char == stringQuote) {
          inString = false;
        }
      } else {
        if (char == '"' || char == "'") {
          inString = true;
          stringQuote = char;
        } else if (char == '{') {
          depth += 1;
        } else if (char == '}') {
          depth -= 1;
          if (depth == 0) {
            break;
          }
        }
      }
      index += 1;
    }

    final jsonText = buffer.toString();
    final decoded = jsonDecode(jsonText);
    final videoRenderers = <Map<String, dynamic>>[];
    _collectVideoRenderers(decoded, videoRenderers);

    return videoRenderers.map((renderer) {
      final videoId = renderer['videoId'] as String?;
      final titleRuns = renderer['title']?['runs'] as List<dynamic>?;
      final title = titleRuns != null && titleRuns.isNotEmpty
          ? titleRuns.first['text'] as String? ?? ''
          : '';
      final thumbnailList = renderer['thumbnail']?['thumbnails'] as List<dynamic>?;
      final thumbnail = thumbnailList != null && thumbnailList.isNotEmpty
          ? thumbnailList.last['url'] as String? ?? ''
          : '';
      final ownerRuns = renderer['ownerText']?['runs'] as List<dynamic>?;
      final channel = ownerRuns != null && ownerRuns.isNotEmpty
          ? ownerRuns.first['text'] as String? ?? ''
          : '';
      return SearchResult(
        videoId: videoId ?? '',
        title: title,
        thumbnailUrl: thumbnail,
        channel: channel,
      );
    }).where((item) => item.videoId.isNotEmpty).toList();
  }

  void _collectVideoRenderers(dynamic node, List<Map<String, dynamic>> results) {
    if (node is Map<String, dynamic>) {
      if (node.containsKey('videoRenderer')) {
        final renderer = node['videoRenderer'];
        if (renderer is Map<String, dynamic>) {
          results.add(renderer);
        }
      }
      for (final value in node.values) {
        _collectVideoRenderers(value, results);
      }
    } else if (node is List) {
      for (final value in node) {
        _collectVideoRenderers(value, results);
      }
    }
  }

  void _selectSearchResult(SearchResult result) {
    _urlController.text = 'https://www.youtube.com/watch?v=${result.videoId}';
    _searchResults = [];
    _searchError = null;
    _loadPreview();
  }

  Future<void> _downloadSelectedFormat() async {
    final info = _info;
    final isAudioOnly = _selectedExportType == ExportType.audioOnly;
    if (info == null) {
      setState(() {
        _errorMessage = '請先取得影片資訊。';
      });
      return;
    }

    final format = isAudioOnly
        ? _getDefaultAudioExtractionFormat(info)
        : _selectedFormat;
    if (format == null) {
      setState(() {
        _errorMessage = '找不到可下載的格式。';
      });
      return;
    }

    setState(() {
      _isDownloading = true;
      _progress = 0;
      _errorMessage = null;
      _statusMessage = '正在下載 ${_selectedExportType == ExportType.videoWithAudio ? '影像+音訊' : '音訊'}...';
    });
    _downloader.resetCancellation();

    final fileName = _sanitizeFileName(info.title);
    final extension = isAudioOnly ? 'm4a' : _extensionForFormat(format);
    final tempDir = await Directory.systemTemp.createTemp('yt2mp4_');
    final tempPath = isAudioOnly
        ? '${tempDir.path}/$fileName.mp4'
        : '${tempDir.path}/$fileName.$extension';
    var downloadedPath = tempPath;

    try {
      try {
        if (isAudioOnly) {
          downloadedPath = await _downloadAndExtractAudio(info, format, tempPath);
        } else {
          await info.download(
            format: format,
            outputPath: tempPath,
            onProgress: (progress) {
              if (mounted) {
                setState(() {
                  _progress = progress;
                });
              }
            },
          );
        }
      } on HttpException catch (error) {
        if (error.message.contains('403')) {
          final refreshedPath = await _retryDownloadWithRefreshedInfo(format, tempPath);
          if (refreshedPath != null) {
            downloadedPath = refreshedPath;
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      String savePath;
      if (_selectedSaveMode == SaveMode.chooseLocation) {
        final bytes = await File(downloadedPath).readAsBytes();
        final path = await FileSaver.instance.saveAs(
          name: fileName,
          bytes: bytes,
          fileExtension: extension,
          mimeType: MimeType.other,
        );
        if (path == null || path.isEmpty) {
          _resetDownloadState('已取消存放位置選擇');
          return;
        }
        savePath = path;
      } else {
        final downloadsPath = await _getDownloadsDirectory();
        savePath = '$downloadsPath/$fileName.$extension';
        await File(downloadedPath).rename(savePath);
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _progress = 1;
        _statusMessage = '下載完成';
      });

      await _showDownloadSuccessDialog(savePath, info.title, format);
    } on DownloadCancelledException {
      _resetDownloadState('下載已取消');
    } catch (error) {
      if (!mounted) {
        return;
      }

      var message = error.toString().replaceFirst('Exception: ', '');
      if (!isAudioOnly &&
          _selectedExportType == ExportType.videoWithAudio &&
          _audioExtractionFormats(info).isNotEmpty) {
        message = '影片下載失敗，請改用 360p 下載或切換至音訊模式。';
        await _showErrorDialog('下載失敗', message);
        if (mounted) {
          setState(() {
            _statusMessage = null;
          });
        }
      } else {
        setState(() {
          _errorMessage = message;
          _statusMessage = null;
        });
      }
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
      _downloader.resetCancellation();
      if (mounted) {
        setState(() {
          _isDownloading = false;
        });
      }
    }
  }

  void _resetDownloadState([String? statusMessage]) {
    if (!mounted) return;
    setState(() {
      _isDownloading = false;
      _progress = 0;
      _errorMessage = null;
      _statusMessage = statusMessage;
    });
  }

  void _cancelDownload() {
    if (!_isDownloading) {
      return;
    }

    _downloader.cancelActiveDownload();
    _resetDownloadState('下載取消中...');
  }

  String _sanitizeFileName(String text) {
    return text.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  }

  String _extensionForFormat(DownloadFormat format) {
    final mime = format.mimeType?.toLowerCase() ?? '';
    if (mime.contains('mp4')) return 'mp4';
    if (mime.contains('webm')) return 'webm';
    if (mime.contains('mpeg')) return 'mp3';
    if (mime.contains('wav')) return 'wav';
    return format.type == FormatType.audioOnly ? 'm4a' : 'mp4';
  }

  Future<String> _getDownloadsDirectory() async {
    final directory = await getDownloadsDirectory();
    if (directory == null) {
      throw Exception('無法取得 Downloads 目錄。');
    }
    return directory.path;
  }

  Future<String?> _retryDownloadWithRefreshedInfo(
    DownloadFormat format,
    String tempPath,
  ) async {
    final url = _urlController.text.trim();
    if (url.isEmpty || _info == null) {
      return null;
    }

    final refreshedInfo = await _yt.getInfo(url);
    DownloadFormat? refreshedFormat;
    final itag = format.itag;
    if (itag != null) {
      for (final f in refreshedInfo.formats.videoWithAudio) {
        if (f.itag == itag) {
          refreshedFormat = f;
          break;
        }
      }
      if (refreshedFormat == null) {
        for (final f in refreshedInfo.formats.audioOnly) {
          if (f.itag == itag) {
            refreshedFormat = f;
            break;
          }
        }
      }
    }

    if (refreshedFormat == null) {
      return null;
    }

    if (_selectedExportType == ExportType.audioOnly) {
      return _downloadAndExtractAudio(refreshedInfo, refreshedFormat, tempPath);
    } else {
      await refreshedInfo.download(
        format: refreshedFormat,
        outputPath: tempPath,
        onProgress: (progress) {
          if (mounted) {
            setState(() {
              _progress = progress;
            });
          }
        },
      );
      return tempPath;
    }
  }

  void _updateSelectedFormat(DownloadFormat? format) {
    if (format == null) return;
    setState(() {
      _selectedFormat = format;
    });
  }

  List<DownloadFormat> _audioExtractionFormats(VideoInfo info) {
    final candidates = info.formats.videoWithAudio
        .where((format) => (format.height ?? 0) <= 360)
        .toList();
    if (candidates.isNotEmpty) {
      return _distinctFormats(candidates);
    }
    return _distinctFormats(info.formats.videoWithAudio);
  }

  List<DownloadFormat> _distinctFormats(List<DownloadFormat> formats) {
    final seen = <Object>{};
    final unique = <DownloadFormat>[];
    for (final format in formats) {
      final key = format.itag ?? format.url;
      if (seen.add(key)) {
        unique.add(format);
      }
    }
    return unique;
  }

  DownloadFormat? _getDefaultAudioExtractionFormat(VideoInfo info) {
    final candidates = _audioExtractionFormats(info);
    return candidates.isNotEmpty ? candidates.first : null;
  }

  Future<String> _downloadAndExtractAudio(
    VideoInfo info,
    DownloadFormat format,
    String outputVideoPath,
  ) async {
    await info.download(
      format: format,
      outputPath: outputVideoPath,
      onProgress: (progress) {
        if (mounted) {
          setState(() {
            _progress = progress * 0.7;
          });
        }
      },
    );

    final outputAudioPath = outputVideoPath.replaceAll(RegExp(r'\.[^.]+$'), '.m4a');
    final session = await FFmpegKit.execute(
      '-y -i "$outputVideoPath" -vn -c:a aac -b:a 128k "$outputAudioPath"',
    );
    final returnCode = await session.getReturnCode();
    final success = ReturnCode.isSuccess(returnCode);
    if (!success) {
      final logs = await session.getAllLogsAsString();
      throw Exception('音訊抽離失敗: $logs');
    }

    final extractedFile = File(outputAudioPath);
    if (!await extractedFile.exists()) {
      throw Exception('音訊抽離後檔案不存在');
    }

    await File(outputVideoPath).delete();
    return outputAudioPath;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFFE8D8), Color(0xFFF7F2E8), Color(0xFFE7EEFF)],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1180),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeroCard(context),
                    const SizedBox(height: 20),
                    _buildComposerCard(context),
                    const SizedBox(height: 20),
                    _buildPreviewCard(context),
                    const SizedBox(height: 20),
                    _buildDownloadCard(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroCard(BuildContext context) {
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'YouTube 影音下載器',
            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  color: _ink,
                  fontWeight: FontWeight.w800,
                ),
          ),
          const SizedBox(height: 12),
          Text(
            '使用 yt_downloader 取得 YouTube 影片與音訊格式，一鍵下載並顯示進度。',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: _muted,
                  height: 1.6,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildComposerCard(BuildContext context) {
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '影片網址',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: _ink,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _urlController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              hintText: '輸入網址或關鍵字搜尋 (例如：貓咪, KTV 歌曲)',
              errorText: _errorMessage,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
            ),
            minLines: 1,
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _isFetching ? null : _loadPreview,
                  style: FilledButton.styleFrom(
                    backgroundColor: _accentAlt,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                  ),
                  child: Text(_isFetching
                      ? '讀取中...'
                      : _isYouTubeLink(_urlController.text.trim())
                          ? '載入預覽'
                          : '搜尋影片'),
                ),
              ),
            ],
          ),
          if (_isSearching) ...[
            const SizedBox(height: 12),
            Text(
              '搜尋中，請稍候...',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: _accent,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
          if (_searchError != null) ...[
            const SizedBox(height: 12),
            Text(
              _searchError!,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
          if (_searchResults.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '搜尋結果',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: _ink,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 10),
            for (final result in _searchResults) ...[
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 0),
                leading: result.thumbnailUrl.isNotEmpty
                    ? Image.network(
                        result.thumbnailUrl,
                        width: 96,
                        fit: BoxFit.cover,
                      )
                    : null,
                title: Text(result.title),
                subtitle: Text(result.channel),
                onTap: () => _selectSearchResult(result),
              ),
            ],
          ],
          if (_statusMessage != null && _searchResults.isEmpty) ...[
            const SizedBox(height: 12),
            Text(
              _statusMessage!,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: _accent,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPreviewCard(BuildContext context) {
    final info = _info;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '影片預覽',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: _ink,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 14),
          if (info == null) ...[
            Text(
              '請先輸入 YouTube 連結後載入預覽。',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: _muted,
                  ),
            ),
          ] else ...[
            Text(
              info.title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: _ink,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _InfoRow(label: '影片 ID', value: info.videoId),
                _InfoRow(
                  label: '格式數量',
                  value:
                      '${info.formats.videoWithAudio.length} 影音格式 / ${info.formats.audioOnly.length} 音訊格式',
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDownloadCard(BuildContext context) {
    final info = _info;
    final formats = _selectedExportType == ExportType.videoWithAudio
        ? info?.formats.videoWithAudio ?? []
        : info == null
            ? []
            : _audioExtractionFormats(info);
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '下載設定',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: _ink,
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 14),
          if (info == null) ...[
            Text(
              '尚未載入任何影片資訊。',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: _muted,
                  ),
            ),
          ] else ...[
            SegmentedButton<ExportType>(
              segments: [
                ButtonSegment(
                  value: ExportType.videoWithAudio,
                  label: const Text('影像+音訊'),
                  enabled: info.formats.videoWithAudio.isNotEmpty,
                ),
                ButtonSegment(
                  value: ExportType.audioOnly,
                  label: const Text('單純音訊'),
                  enabled: info.formats.audioOnly.isNotEmpty,
                ),
              ],
              selected: {_selectedExportType},
              onSelectionChanged: _isDownloading
                  ? null
                  : (selection) {
                      setState(() {
                        _selectedExportType = selection.first;
                        _selectedFormat = _selectedExportType == ExportType.videoWithAudio
                            ? info.formats.best
                            : _getDefaultAudioExtractionFormat(info);
                      });
                    },
            ),
            const SizedBox(height: 18),
            if (_selectedExportType == ExportType.videoWithAudio)
              _buildQualityQuickSelect(info),
            if (_selectedExportType == ExportType.audioOnly) ...[
              const SizedBox(height: 12),
              Text(
                '音訊模式將下載',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _muted,
                      height: 1.45,
                    ),
              ),
            ],
            if (_selectedExportType == ExportType.videoWithAudio)
              DropdownButtonFormField<DownloadFormat>(
                value: _selectedFormat,
                items: formats
                    .map(
                      (format) => DropdownMenuItem<DownloadFormat>(
                        value: format,
                        child: Text(_formatLabel(format)),
                      ),
                    )
                    .toList(),
                onChanged: _isDownloading ? null : _updateSelectedFormat,
                decoration: InputDecoration(
                  labelText: '選擇影音品質',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(18),
                    borderSide: BorderSide.none,
                  ),
                ),
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  'm4a格式',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: _ink,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            const SizedBox(height: 18),
            SegmentedButton<SaveMode>(
              segments: const [
                ButtonSegment(
                  value: SaveMode.defaultLocation,
                  label: Text('預設位置'),
                  icon: Icon(Icons.folder_open_outlined),
                ),
                ButtonSegment(
                  value: SaveMode.chooseLocation,
                  label: Text('另存新檔'),
                  icon: Icon(Icons.save_alt_outlined),
                ),
              ],
              selected: {_selectedSaveMode},
              onSelectionChanged: _isDownloading
                  ? null
                  : (selection) {
                      setState(() {
                        _selectedSaveMode = selection.first;
                      });
                    },
            ),
            const SizedBox(height: 18),
            if (_isDownloading) ...[
              LinearProgressIndicator(
                value: _progress,
                color: _accentAlt,
                backgroundColor: _accentAlt.withOpacity(0.2),
              ),
              const SizedBox(height: 12),
              Text(
                '進度：${(_progress * 100).toStringAsFixed(0)}%',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: _ink,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 18),
            ],
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _isDownloading ? null : _downloadSelectedFormat,
                    style: FilledButton.styleFrom(
                      backgroundColor: _accentAlt,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                    ),
                    icon: _isDownloading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.download_rounded),
                    label: Text(
                      _isDownloading ? '下載中' : '開始下載',
                    ),
                  ),
                ),
                if (_isDownloading) ...[
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: _cancelDownload,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _accentAlt,
                      padding: const EdgeInsets.symmetric(
                        vertical: 18,
                        horizontal: 16,
                      ),
                    ),
                    child: const Text('取消'),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQualityQuickSelect(VideoInfo info) {
    final qualities = info.formats.videoWithAudio
        .map((format) => format.videoQuality)
        .where((q) => q != null)
        .cast<VideoQuality>()
        .toSet()
        .toList()
      ..sort((a, b) => a.height.compareTo(b.height));

    if (qualities.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '快速選擇畫質',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: _ink,
                fontWeight: FontWeight.w700,
              ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          children: qualities.map((quality) {
            final format = info.formats.forQuality(quality);
            if (format == null) return const SizedBox.shrink();
            return ChoiceChip(
              label: Text(quality.label),
              selected: _selectedFormat == format,
              onSelected: _isDownloading
                  ? null
                  : (_) => _updateSelectedFormat(format),
            );
          }).toList(),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  String _formatLabel(DownloadFormat format) {
    final videoLabel = format.videoQuality?.label;
    final audioLabel = format.audioQuality?.label;
    final typeLabel = format.type == FormatType.audioOnly ? '音訊' : '影音';
    final mime = format.mimeType?.split('/').last.toUpperCase();
    return [typeLabel, videoLabel ?? audioLabel, mime]
        .where((part) => part != null && part.isNotEmpty)
        .join(' • ');
  }

  Future<void> _showErrorDialog(String title, String message) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('確定'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showDownloadSuccessDialog(
    String savePath,
    String title,
    DownloadFormat format,
  ) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('下載成功'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('《$title》已成功儲存。'),
              const SizedBox(height: 12),
              Text('格式：${_formatLabel(format)}'),
              const SizedBox(height: 8),
              Text('儲存位置：$savePath'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('確定'),
            ),
          ],
        );
      },
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _DownloaderHomePageState._surface,
        borderRadius: BorderRadius.circular(30),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 28,
            offset: Offset(0, 16),
          ),
        ],
      ),
      child: Padding(padding: const EdgeInsets.all(24), child: child),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: _DownloaderHomePageState._muted)),
        Text(value, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: _DownloaderHomePageState._ink, fontWeight: FontWeight.w700)),
      ],
    );
  }
}

class SearchResult {
  final String videoId;
  final String title;
  final String thumbnailUrl;
  final String channel;

  SearchResult({
    required this.videoId,
    required this.title,
    required this.thumbnailUrl,
    required this.channel,
  });
}

enum ExportType { videoWithAudio, audioOnly }

enum SaveMode { defaultLocation, chooseLocation }
