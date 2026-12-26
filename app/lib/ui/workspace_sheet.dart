import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../theme/app_theme.dart';

/// Workspace file explorer + code previewer + 1-tap `@path` reference insertion.
class WorkspaceSheet extends StatefulWidget {
  const WorkspaceSheet({
    super.key,
    required this.controller,
    required this.onInsertReference,
  });

  final AppController controller;
  final void Function(String relPath) onInsertReference;

  @override
  State<WorkspaceSheet> createState() => _WorkspaceSheetState();
}

class _WorkspaceSheetState extends State<WorkspaceSheet> {
  String _rel = '.';
  List<FsEntry> _entries = const [];
  bool _loading = true;
  String? _error;

  String? _previewPath;
  String? _previewContent;
  bool _previewTruncated = false;
  bool _previewBinary = false;

  String get _root => widget.controller.activeSession?.cwd ?? widget.controller.defaultCwd;

  @override
  void initState() {
    super.initState();
    _loadDir('.');
  }

  Future<void> _loadDir(String rel) async {
    final client = widget.controller.client;
    if (client == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _previewPath = null;
    });
    try {
      final res = await client.listDir(_root, rel: rel);
      if (!mounted) return;
      setState(() {
        _rel = res.rel;
        _entries = res.entries;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _openFile(String rel) async {
    final client = widget.controller.client;
    if (client == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await client.readFile(_root, rel);
      if (!mounted) return;
      setState(() {
        _previewPath = res.path;
        _previewContent = res.content;
        _previewTruncated = res.truncated;
        _previewBinary = res.isBinary;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _goUp() {
    if (_previewPath != null) {
      setState(() => _previewPath = null);
      return;
    }
    if (_rel == '.' || _rel.isEmpty) return;
    final parts = _rel.split('/');
    parts.removeLast();
    _loadDir(parts.isEmpty ? '.' : parts.join('/'));
  }

  @override
  Widget build(BuildContext context) {
    final ext = MistThemeExt.of(context);
    final scheme = Theme.of(context).colorScheme;

    return DraggableScrollableSheet(
      initialChildSize: 0.8,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (_, scroll) => Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(color: ext.hairline, borderRadius: BorderRadius.circular(999)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Row(
              children: [
                if (_previewPath != null || (_rel != '.' && _rel.isNotEmpty))
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: _goUp,
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Icon(Icons.folder_open_rounded, size: 20, color: scheme.primary),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _previewPath ?? (_rel == '.' ? '워크스페이스' : _rel),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        _root,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: ext.faint),
                      ),
                    ],
                  ),
                ),
                if (_previewPath != null) ...[
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.alternate_email_rounded, size: 16),
                    label: const Text('참조'),
                    onPressed: () {
                      final p = _previewPath!;
                      Navigator.pop(context);
                      widget.onInsertReference(p);
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _previewContent ?? ''));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('파일 내용 복사됨'), behavior: SnackBarBehavior.floating),
                      );
                    },
                  ),
                ] else
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                    onPressed: () => _loadDir(_rel),
                  ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _error != null
                    ? Center(child: Text(_error!, style: TextStyle(color: ext.err)))
                    : _previewPath != null
                        ? _buildPreview(ext)
                        : _buildList(scroll, ext, scheme),
          ),
        ],
      ),
    );
  }

  Widget _buildList(ScrollController scroll, MistThemeExt ext, ColorScheme scheme) {
    if (_entries.isEmpty) {
      return Center(child: Text('비어 있는 폴더입니다', style: TextStyle(color: ext.faint)));
    }
    return ListView.separated(
      controller: scroll,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      itemCount: _entries.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: ext.hairline.withValues(alpha: 0.5)),
      itemBuilder: (_, idx) {
        final e = _entries[idx];
        return ListTile(
          dense: true,
          leading: Icon(
            e.isDir ? Icons.folder_rounded : Icons.description_outlined,
            size: 20,
            color: e.isDir ? scheme.primary : ext.muted,
          ),
          title: Text(
            e.name,
            style: TextStyle(fontSize: 13.5, fontWeight: e.isDir ? FontWeight.w600 : FontWeight.w400),
          ),
          trailing: e.isDir
              ? Icon(Icons.chevron_right_rounded, size: 18, color: ext.faint)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_formatBytes(e.size), style: TextStyle(fontSize: 11, color: ext.faint)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.alternate_email_rounded, size: 16, color: scheme.primary),
                      tooltip: '채팅에 @참조 넣기',
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onInsertReference(e.path);
                      },
                    ),
                  ],
                ),
          onTap: () => e.isDir ? _loadDir(e.path) : _openFile(e.path),
        );
      },
    );
  }

  Widget _buildPreview(MistThemeExt ext) {
    if (_previewBinary) {
      return Center(child: Text('바이너리 파일은 미리보기를 지원하지 않습니다.', style: TextStyle(color: ext.muted)));
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_previewTruncated)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('※ 파일이 커서 앞 256 KiB만 표시합니다.', style: TextStyle(fontSize: 12, color: ext.warn)),
            ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: ext.codeFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: ext.hairline, width: 0.8),
            ),
            child: SelectableText(
              _previewContent ?? '',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  String _formatBytes(int b) {
    if (b < 1024) return '${b}B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)}K';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)}M';
  }
}
